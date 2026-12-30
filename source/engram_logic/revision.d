module engram_logic.revision;

import std.algorithm : canFind, sort, startsWith;
import std.exception : collectException;
import std.conv : to;
import std.json;
import std.math : sqrt;
import std.process : environment, execute;
import std.string : indexOf, strip;

import engram_logic.engram;
import engram_logic.graph;
import engram_logic.solver;

/// One ranked fault suspect returned by algorithmic debugging.
struct SuspectRank
{
	string targetId;
	bool isEdge = true;
	string from;
	string to;
	double score = 0.0;
	string reason;
}

/// Fault-localization report comparing expected proof states to observed assertions.
struct FaultLocalization
{
	bool diverging;
	/// True when intermediate runtime assertions are absent (honest uncertainty).
	bool partialObservability;
	string primarySuspectId;
	bool primaryIsEdge = true;
	double confidence = 0.0;
	SuspectRank[] rankedSuspects;
	string[] recommendedProbes;
	string explanation;
}

/// Compare expected intermediate states against observed assertions in an engram.
/// When intermediate probes are missing, honestly returns a ranked suspect set instead of claiming certainty.
FaultLocalization localizeFault(const PropertyGraph g, ref const Engram engram,
	const(Engram)[] history = null)
{
	FaultLocalization fl;

	// Check explicit intermediate assertions first (Shapiro's algorithmic debugging).
	bool sawAnyObservedIntermediate = false;
	bool prevObservedTrue = true;
	foreach (idx, ref a; engram.observedIntermediateAssertions)
	{
		if (!a.isObserved)
			continue;

		bool isFinal = (idx + 1 == engram.observedIntermediateAssertions.length);
		if (!isFinal)
			sawAnyObservedIntermediate = true;

		if (a.expected != a.observed && prevObservedTrue)
		{
			// Exact divergence isolated when either intermediate probes exist or single-hop chain.
			if (!isFinal || sawAnyObservedIntermediate || engram.pathEdgeIds.length <= 1)
			{
				fl.diverging = true;
				fl.partialObservability = false;
				fl.primarySuspectId = a.nodeOrEdgeId;
				auto ge = g.getEdge(a.nodeOrEdgeId);
				fl.primaryIsEdge = (ge !is null);
				fl.confidence = 1.0;

				SuspectRank sr;
				sr.targetId = a.nodeOrEdgeId;
				sr.isEdge = fl.primaryIsEdge;
				if (ge !is null)
				{
					sr.from = ge.from;
					sr.to = ge.to;
				}
				sr.score = 1.0;
				sr.reason = "earliest_observed_divergence: expected=" ~ a.expected.to!string
					~ " observed=" ~ a.observed.to!string
					~ (a.detail.length ? (" (" ~ a.detail ~ ")") : "");
				fl.rankedSuspects ~= sr;
				fl.explanation = "Exact fault localized at " ~ a.nodeOrEdgeId ~ " from observed intermediate assertions.";
				return fl;
			}
		}
		prevObservedTrue = a.observed;
	}

	if (engram.finalOutcome)
	{
		fl.diverging = false;
		fl.explanation = "No divergence observed; engram succeeded.";
		return fl;
	}

	// Partial observability: final outcome failed, intermediate assertions absent.
	fl.diverging = true;
	fl.partialObservability = true;

	SuspectRank[] suspects;
	string[] pathEdges = engram.pathEdgeIds.dup;
	if (pathEdges.length == 0 && engram.pathNodeIds.length >= 2)
	{
		for (size_t i = 0; i + 1 < engram.pathNodeIds.length; i++)
		{
			foreach (eid; g.outgoingIds(engram.pathNodeIds[i]))
			{
				auto e = g.getEdge(eid);
				if (e !is null && e.to == engram.pathNodeIds[i + 1] && isTraversableInferenceEdge(e.kind))
				{
					pathEdges ~= eid;
					break;
				}
			}
		}
	}

	size_t totalFailHistory = 1;
	foreach (ref he; history)
		if (!he.finalOutcome)
			totalFailHistory++;

	foreach (idx, eid; pathEdges)
	{
		auto e = g.getEdge(eid);
		double contraRate = 0.25;
		double lifecycleBoost = 0.0;
		string from = "";
		string to = "";
		if (e !is null)
		{
			from = e.from;
			to = e.to;
			double total = cast(double)(e.weight.corroborations + e.weight.contradictions + 1);
			contraRate = cast(double)(e.weight.contradictions) / total;
			if (e.weight.lifecycle == RuleLifecycle.contested_hypothesis)
				lifecycleBoost = 0.35;
			else if (e.weight.lifecycle == RuleLifecycle.maybe_rule)
				lifecycleBoost = 0.15;
		}

		// Spectrum-based Ochiai-like score over history when available.
		size_t failTouch = 1;
		size_t passTouch = 0;
		foreach (ref he; history)
		{
			if (he.id == engram.id) continue;
			if (he.pathEdgeIds.canFind(eid))
			{
				if (he.finalOutcome) passTouch++;
				else failTouch++;
			}
		}
		double ochiaiDen = sqrt(cast(double) totalFailHistory * cast(double)(failTouch + passTouch));
		double ochiai = ochiaiDen > 0.0 ? cast(double) failTouch / ochiaiDen : 0.0;

		// Slight tie-breaker favoring later edges on the chain (closer to observed failure).
		double prox = pathEdges.length > 0 ? cast(double)(idx + 1) / cast(double) pathEdges.length : 0.5;
		double score = 0.45 * ochiai + 0.35 * contraRate + lifecycleBoost + 0.05 * prox;
		if (score > 0.98) score = 0.98;

		SuspectRank sr;
		sr.targetId = eid;
		sr.isEdge = true;
		sr.from = from;
		sr.to = to;
		sr.score = score;
		sr.reason = "unobserved_chain_ochiai=" ~ format2(ochiai) ~ " contra=" ~ format2(contraRate)
			~ (e !is null ? (" lifecycle=" ~ lifecycleName(e.weight.lifecycle)) : "");
		suspects ~= sr;
	}

	suspects.sort!((a, b) {
		if (a.score != b.score) return a.score > b.score;
		return a.targetId < b.targetId;
	});

	fl.rankedSuspects = suspects;
	if (suspects.length > 0)
	{
		fl.primarySuspectId = suspects[0].targetId;
		fl.primaryIsEdge = suspects[0].isEdge;
		fl.confidence = suspects[0].score;
	}

	// Recommend midpoint binary-search probes to collapse uncertainty fastest.
	if (pathEdges.length >= 2)
	{
		size_t mid = pathEdges.length / 2;
		auto me = g.getEdge(pathEdges[mid]);
		if (me !is null)
			fl.recommendedProbes ~= me.from;
		if (pathEdges.length >= 4)
		{
			auto q1 = g.getEdge(pathEdges[pathEdges.length / 4]);
			auto q3 = g.getEdge(pathEdges[(3 * pathEdges.length) / 4]);
			if (q1 !is null && !fl.recommendedProbes.canFind(q1.from)) fl.recommendedProbes ~= q1.from;
			if (q3 !is null && !fl.recommendedProbes.canFind(q3.from)) fl.recommendedProbes ~= q3.from;
		}
	}
	fl.explanation = "Partial observability: no intermediate probes were observed; ranked "
		~ suspects.length.to!string ~ " suspect edge(s) and recommended "
		~ fl.recommendedProbes.length.to!string ~ " discriminating probe(s).";
	return fl;
}

/// Kind of structural repair proposed after fault localization.
enum PatchKind
{
	none,
	inhibits_exception,
	latent_node_split,
	deprecate_macro
}

/// Active experiment/assertion specification emitted when inventing a latent node.
struct ExperimentSpec
{
	string latentNodeId;
	string hypothesis;
	string[] probeConditions;
	string expectedPassCase;
	string expectedFailCase;
	string assertionCommand;
}

/// Candidate graph edit returned by a statistical or LLM proposer.
struct CandidatePatch
{
	PatchKind kind = PatchKind.none;
	string proposerName;
	bool unavailable;
	string targetEdgeId;
	string conditionNodeId;
	string mintedLatentNodeId;
	string[] separatingFeatures;
	double separationScore = 0.0;
	ExperimentSpec experiment;
	string rationale;
}

/// Pluggable interface allowing offline deterministic feature separation or external LLM proposers.
interface IHypothesisProposer
{
	string name() const;
	CandidatePatch propose(const PropertyGraph g, const(Engram)[] passing, const(Engram)[] failing,
		string suspectEdgeId, string suspectFrom, string suspectTo);
}

/// Zero-API-key deterministic proposer separating passing vs failing engrams by context feature overlap.
/// Falls back to conflict-triggered latent node splitting when no observable feature separates the clusters.
class DeterministicFeatureProposer : IHypothesisProposer
{
	override string name() const
	{
		return "deterministic-feature-separator";
	}

	override CandidatePatch propose(const PropertyGraph g, const(Engram)[] passing, const(Engram)[] failing,
		string suspectEdgeId, string suspectFrom, string suspectTo)
	{
		CandidatePatch patch;
		patch.proposerName = name();
		patch.targetEdgeId = suspectEdgeId;

		auto edge = g.getEdge(suspectEdgeId);
		if (edge !is null && edge.isMacro && failing.length > 0)
		{
			patch.kind = PatchKind.deprecate_macro;
			patch.separationScore = 1.0;
			patch.rationale = "Macro shortcut edge contradicted; roll back to retained primitive edges before patching.";
			return patch;
		}

		if (failing.length == 0)
		{
			patch.rationale = "No failing engrams supplied.";
			return patch;
		}

		// Score every observable context feature across failing vs passing engrams.
		string[] allFeats;
		foreach (ref e; failing)
			foreach (f; e.contextSubgraph)
				if (!allFeats.canFind(f))
					allFeats ~= f;
		allFeats.sort();

		string bestFeat = "";
		double bestScore = 0.0;
		bool bestClean = false;

		foreach (feat; allFeats)
		{
			size_t failWith = 0;
			foreach (ref e; failing)
				if (e.contextSubgraph.canFind(feat))
					failWith++;

			size_t passWith = 0;
			foreach (ref e; passing)
				if (e.contextSubgraph.canFind(feat))
					passWith++;

			double failRate = cast(double) failWith / cast(double) failing.length;
			double passRate = passing.length > 0 ? cast(double) passWith / cast(double) passing.length : 0.0;
			double separation = failRate - passRate;
			bool clean = (failRate == 1.0 && passRate == 0.0);

			if (clean && !bestClean)
			{
				bestClean = true;
				bestScore = separation;
				bestFeat = feat;
			}
			else if (clean == bestClean && separation > bestScore)
			{
				bestScore = separation;
				bestFeat = feat;
			}
		}

		if (bestFeat.length && (bestClean || bestScore >= 0.75))
		{
			patch.kind = PatchKind.inhibits_exception;
			patch.conditionNodeId = bestFeat.startsWith("cond:") ? bestFeat : ("cond:" ~ bestFeat);
			patch.separatingFeatures = [bestFeat];
			patch.separationScore = bestScore;
			patch.rationale = "Observable condition '" ~ bestFeat ~ "' separates failing ("
				~ failing.length.to!string ~ ") from passing (" ~ passing.length.to!string
				~ ") contexts with margin " ~ format2(bestScore) ~ ".";
			return patch;
		}

		// Conflict-triggered node splitting (predicate invention):
		// Same observable features appear in both passing and failing episodes -> mint anonymous latent node!
		patch.kind = PatchKind.latent_node_split;
		patch.separationScore = bestScore;
		patch.rationale = "No observable feature cleanly separates passing (" ~ passing.length.to!string
			~ ") vs failing (" ~ failing.length.to!string ~ ") engrams on " ~ suspectEdgeId
			~ " (best margin=" ~ format2(bestScore)
			~ "); minting anonymous latent concept node to split conflicting contexts.";
		patch.experiment.hypothesis = "Unobserved state variable splits " ~ suspectFrom ~ " -> " ~ suspectTo;
		patch.experiment.probeConditions = ["toggle_hidden_state", "capture_intermediate_assertion"];
		patch.experiment.expectedPassCase = passing.length ? passing[0].id : "baseline_pass";
		patch.experiment.expectedFailCase = failing[0].id;
		patch.experiment.assertionCommand = "engram-logic verify <graph> --engram <probe-engram.json> --json";
		return patch;
	}
}

/// Optional OpenAI-compatible / UniProvider HTTP proposer configured strictly via env vars (no secrets stored).
class OpenAICompatibleProposer : IHypothesisProposer
{
	override string name() const
	{
		return "openai-compatible-env-proposer";
	}

	override CandidatePatch propose(const PropertyGraph g, const(Engram)[] passing, const(Engram)[] failing,
		string suspectEdgeId, string suspectFrom, string suspectTo)
	{
		CandidatePatch patch;
		patch.proposerName = name();
		patch.targetEdgeId = suspectEdgeId;

		string baseUrl = environment.get("ENGRAM_LOGIC_API_BASE", "").strip();
		string apiKey = environment.get("ENGRAM_LOGIC_API_KEY", "").strip();
		string model = environment.get("ENGRAM_LOGIC_MODEL", "").strip();

		if (!baseUrl.length || !apiKey.length || !model.length)
		{
			patch.unavailable = true;
			patch.rationale = "OpenAI-compatible proposer unconfigured; set ENGRAM_LOGIC_API_BASE, ENGRAM_LOGIC_API_KEY, and ENGRAM_LOGIC_MODEL.";
			return patch;
		}

		// Build minimal JSON payload strictly scoped to the failing subgraph and engram diff.
		JSONValue userObj = JSONValue.emptyObject;
		userObj["suspectEdgeId"] = suspectEdgeId;
		userObj["from"] = suspectFrom;
		userObj["to"] = suspectTo;
		JSONValue[] passCtx;
		foreach (ref e; passing) passCtx ~= stringArrayToJson(e.contextSubgraph);
		JSONValue[] failCtx;
		foreach (ref e; failing) failCtx ~= stringArrayToJson(e.contextSubgraph);
		userObj["passingContexts"] = JSONValue(passCtx);
		userObj["failingContexts"] = JSONValue(failCtx);

		JSONValue body_ = JSONValue.emptyObject;
		body_["model"] = model;
		body_["temperature"] = 0.0;
		JSONValue sysMsg = JSONValue.emptyObject;
		sysMsg["role"] = "system";
		sysMsg["content"] = "Return JSON only: {\"kind\":\"inhibits_exception|latent_node_split\",\"condition\":\"...\",\"rationale\":\"...\"}.";
		JSONValue usrMsg = JSONValue.emptyObject;
		usrMsg["role"] = "user";
		usrMsg["content"] = userObj.toString();
		body_["messages"] = JSONValue([sysMsg, usrMsg]);

		string endpoint = baseUrl;
		if (endpoint.length && endpoint[$ - 1] == '/')
			endpoint = endpoint[0 .. $ - 1];
		endpoint ~= "/chat/completions";

		try
		{
			// Pass Authorization via header and payload via stdin (`--data-binary @-`) so secrets stay out of argv logs.
			import std.file : tempDir, remove, write;
			import std.path : buildPath;
			import std.uuid : randomUUID;
			auto payloadFile = buildPath(tempDir(), "engram-logic-req-" ~ randomUUID().toString() ~ ".json");
			scope (exit) collectException(remove(payloadFile));
			write(payloadFile, body_.toString());

			auto hdrFile = buildPath(tempDir(), "engram-logic-hdr-" ~ randomUUID().toString() ~ ".txt");
			scope (exit) collectException(remove(hdrFile));
			write(hdrFile, "Authorization: Bearer " ~ apiKey ~ "\nContent-Type: application/json\n");

			auto res = execute([
				"curl", "-sS", "--max-time", "20",
				"-X", "POST", endpoint,
				"-H", "@" ~ hdrFile,
				"--data-binary", "@" ~ payloadFile
			]);
			if (res.status != 0)
			{
				patch.unavailable = true;
				patch.rationale = "HTTP proposer request failed with exit code " ~ res.status.to!string;
				return patch;
			}
			auto resp = parseJSON(res.output);
			auto choices = "choices" in resp;
			if (choices is null || choices.type != JSONType.array || choices.array.length == 0)
			{
				patch.unavailable = true;
				patch.rationale = "HTTP proposer response missing choices array.";
				return patch;
			}
			auto content = choices.array[0]["message"]["content"].str;
			auto prop = parseJSON(content);
			string kindStr = getStr(prop, "kind", "none");
			if (kindStr == "inhibits_exception")
			{
				string cond = getStr(prop, "condition");
				if (cond.length)
				{
					patch.kind = PatchKind.inhibits_exception;
					patch.conditionNodeId = cond.startsWith("cond:") ? cond : ("cond:" ~ cond);
					patch.separatingFeatures = [cond];
					patch.separationScore = 0.8;
					patch.rationale = getStr(prop, "rationale", "Proposed by OpenAI-compatible endpoint.");
				}
			}
			else if (kindStr == "latent_node_split")
			{
				patch.kind = PatchKind.latent_node_split;
				patch.rationale = getStr(prop, "rationale", "Proposed latent split by OpenAI-compatible endpoint.");
			}
		}
		catch (Exception ex)
		{
			patch.unavailable = true;
			patch.rationale = "OpenAI-compatible proposer error: " ~ ex.msg;
		}
		return patch;
	}
}

/// Apply a proposed patch to the graph while retaining scoped provenance certificates.
/// Returns true if the graph topology was updated.
bool applyPatch(PropertyGraph g, ref CandidatePatch patch, const(Engram)[] failing, const(Engram)[] passing)
{
	if (patch.kind == PatchKind.none || patch.unavailable)
		return false;

	if (patch.kind == PatchKind.deprecate_macro)
	{
		string[] retained;
		return rollbackMacroEdge(g, patch.targetEdgeId, retained);
	}

	if (patch.kind == PatchKind.inhibits_exception)
	{
		auto edge = g.getEdge(patch.targetEdgeId);
		if (edge is null)
			return false;

		g.ensureNode(patch.conditionNodeId, NodeKind.condition, normalizeConditionToken(patch.conditionNodeId));
		SemiringWeight w;
		w.corroborations = cast(uint) failing.length;
		w.contradictions = 0;
		w.cert.scopeTag = "exception_patch";
		w.cert.note = patch.rationale;
		foreach (f; patch.separatingFeatures)
			w.cert.addCondition(f);
		foreach (ref e; failing)
			w.cert.addSupport(e.id);
		foreach (ref e; passing)
			w.cert.addCondition("pass_ref:" ~ e.id);
		w.recomputeLifecycle();

		// Target the rule label if present so equivalent rules share the guard; otherwise target the edge ID.
		string target = edge.ruleLabel.length ? edge.ruleLabel : edge.id;
		g.addEdge(patch.conditionNodeId, target, EdgeKind.inhibits, w);
		foreach (ref e; failing)
		{
			string engRef = "engram:" ~ e.id;
			g.ensureNode(engRef, NodeKind.engram_ref, e.id);
			g.addEdge(patch.conditionNodeId, engRef, EdgeKind.derived_from);
		}
		return true;
	}

	if (patch.kind == PatchKind.latent_node_split)
	{
		auto edge = g.getEdge(patch.targetEdgeId);
		if (edge is null)
			return false;

		string[string] attrs;
		attrs["split_edge"] = edge.id;
		attrs["split_from"] = edge.from;
		attrs["split_to"] = edge.to;
		attrs["passing_count"] = passing.length.to!string;
		attrs["failing_count"] = failing.length.to!string;
		attrs["status"] = "unverified_hypothesis";
		string latentId = g.addAnonymousConcept(attrs, patch.rationale);
		patch.mintedLatentNodeId = latentId;
		patch.experiment.latentNodeId = latentId;

		SemiringWeight w;
		w.corroborations = cast(uint) failing.length;
		w.contradictions = 0;
		w.lifecycle = RuleLifecycle.maybe_rule;
		w.cert.scopeTag = "latent_split";
		w.cert.note = patch.rationale;
		w.cert.addCondition(latentId);
		foreach (ref e; failing)
			w.cert.addSupport(e.id);
		foreach (ref e; passing)
			w.cert.addCondition("pass_ref:" ~ e.id);

		g.addEdge(latentId, edge.id, EdgeKind.inhibits, w);
		foreach (ref e; failing)
		{
			string engRef = "engram:" ~ e.id;
			g.ensureNode(engRef, NodeKind.engram_ref, e.id);
			g.addEdge(latentId, engRef, EdgeKind.derived_from);
		}
		foreach (ref e; passing)
		{
			string engRef = "engram:" ~ e.id;
			g.ensureNode(engRef, NodeKind.engram_ref, e.id);
			g.addEdge(latentId, engRef, EdgeKind.observed_in);
		}
		return true;
	}

	return false;
}

/// Metrics returned by wake-sleep global refactoring.
struct RefactoringReport
{
	size_t totalInhibitsBefore;
	size_t totalInhibitsAfter;
	size_t bloatedTargetsBefore;
	size_t bloatedTargetsAfter;
	size_t maxExceptionChainBefore;
	size_t maxExceptionChainAfter;
	size_t duplicatesMerged;
	size_t abstractionsCreated;
	size_t macroEdgesCompiled;
	size_t degeneracyPathsPreserved;
	size_t provenanceCertificatesPreserved;
	string[] createdGuardIds;
}

/// Wake-sleep global refactoring pass:
/// - Deduplicates identical overlapping `inhibits` edges while merging provenance certificates.
/// - Compresses bloated exception chains (`>= minExceptionBloat` inhibitors on one target)
///   into reusable intermediate `abstract_guard_N` abstractions.
/// - Preserves structural degeneracy (never removes overlapping backup inference paths).
RefactoringReport wakeSleepRefactor(PropertyGraph g, uint minExceptionBloat = 3,
	const(Engram)[] engrams = null, uint minMacroFreq = 3)
{
	RefactoringReport rep;

	// Measure degeneracy pairs before refactoring strictly over code/inference nodes
	// (ignoring engram_ref/condition/abstract_guard/latent nodes so scaling stays fast).
	struct NodePair { string from; string to; size_t paths; }
	NodePair[] degeneratePairs;
	string[] infNodes;
	foreach (nid; g.nodeOrder)
	{
		auto n = g.getNode(nid);
		if (n is null) continue;
		if (n.kind == NodeKind.engram_ref || n.kind == NodeKind.condition
			|| n.kind == NodeKind.abstract_guard || n.kind == NodeKind.latent_concept)
			continue;
		infNodes ~= nid;
	}
	if (infNodes.length <= 160)
	{
		foreach (src; infNodes)
		{
			if (g.outgoingIds(src).length < 2) continue;
			foreach (dst; infNodes)
			{
				if (src == dst) continue;
				if (g.incomingIds(dst).length < 2) continue;
				size_t count = countDistinctPaths(g, src, dst, null, 8, 6);
				if (count >= 2)
					degeneratePairs ~= NodePair(src, dst, count);
			}
		}
	}

	// Measure exception fan-in before refactoring.
	string[][string] inhibsByTarget;
	foreach (eid; g.edgeOrder)
	{
		auto e = g.getEdge(eid);
		if (e !is null && isExceptionEdge(e.kind))
			inhibsByTarget[e.to] ~= eid;
	}
	rep.totalInhibitsBefore = g.countExceptionEdges();
	foreach (target, eids; inhibsByTarget)
	{
		if (eids.length > rep.maxExceptionChainBefore)
			rep.maxExceptionChainBefore = eids.length;
		if (eids.length >= minExceptionBloat)
			rep.bloatedTargetsBefore++;
	}

	// Pass 1: Deduplicate identical `(from, to, kind)` exception edges while merging certificates.
	string[] toRemoveDup;
	string[string] canonicalEdge;
	foreach (eid; g.edgeOrder)
	{
		auto e = g.getEdge(eid);
		if (e is null || !isExceptionEdge(e.kind))
			continue;
		string key = e.from ~ "|" ~ e.to ~ "|" ~ edgeKindName(e.kind);
		if (auto canonIdPtr = key in canonicalEdge)
		{
			auto canon = g.getEdgeMut(*canonIdPtr);
			if (canon !is null)
			{
				canon.weight.corroborations += e.weight.corroborations;
				canon.weight.contradictions += e.weight.contradictions;
				canon.weight.cert.mergeFrom(e.weight.cert);
				canon.weight.recomputeLifecycle();
				rep.provenanceCertificatesPreserved++;
			}
			toRemoveDup ~= eid;
			rep.duplicatesMerged++;
		}
		else
		{
			canonicalEdge[key] = eid;
		}
	}
	foreach (eid; toRemoveDup)
		g.removeEdge(eid);

	// Recompute inhibitors per target after dedup.
	inhibsByTarget = null;
	foreach (eid; g.edgeOrder)
	{
		auto e = g.getEdge(eid);
		if (e !is null && isExceptionEdge(e.kind))
			inhibsByTarget[e.to] ~= eid;
	}

	// Pass 2: Collapse bloated exception fan-in into reusable `abstract_guard_N` abstractions
	// (folding additional observable inhibitors into an existing guard for that target so guards themselves don't bloat).
	auto targets = inhibsByTarget.keys;
	targets.sort();
	foreach (target; targets)
	{
		auto eids = inhibsByTarget[target];
		if (eids.length < minExceptionBloat)
			continue;

		string[] obsEids;
		string[] existingGuardEdgeIds;
		foreach (eid; eids)
		{
			auto e = g.getEdge(eid);
			if (e is null) continue;
			auto srcNode = g.getNode(e.from);
			if (srcNode !is null && srcNode.kind == NodeKind.latent_concept)
				continue;
			if (srcNode !is null && srcNode.kind == NodeKind.abstract_guard)
			{
				existingGuardEdgeIds ~= eid;
				continue;
			}
			obsEids ~= eid;
		}
		if (obsEids.length == 0)
			continue;
		if (existingGuardEdgeIds.length == 0 && obsEids.length < minExceptionBloat)
			continue;

		string guardId;
		GraphEdge* targetGuardEdge = null;
		SemiringWeight guardWeight;
		if (existingGuardEdgeIds.length > 0)
		{
			targetGuardEdge = g.getEdgeMut(existingGuardEdgeIds[0]);
			guardId = targetGuardEdge.from;
			guardWeight = targetGuardEdge.weight.clone();
		}
		else
		{
			guardId = g.addAbstractGuard("Compressed " ~ obsEids.length.to!string ~ " inhibits edges for " ~ target);
			guardWeight.corroborations = 0;
			guardWeight.contradictions = 0;
			guardWeight.cert.scopeTag = "wake_sleep_abstraction";
		}

		string[] memberConds;
		foreach (eid; obsEids)
		{
			auto e = g.getEdge(eid);
			if (e is null) continue;
			guardWeight.corroborations += e.weight.corroborations;
			guardWeight.contradictions += e.weight.contradictions;
			guardWeight.cert.mergeFrom(e.weight.cert);
			memberConds ~= e.from;

			// Attach subsumed condition -> abstract_guard via `is_a` (preserving exact semantic activation).
			SemiringWeight lw;
			lw.corroborations = e.weight.corroborations;
			lw.cert = e.weight.cert.clone();
			lw.recomputeLifecycle();
			g.addEdge(e.from, guardId, EdgeKind.is_a, lw);
			rep.provenanceCertificatesPreserved++;
		}
		guardWeight.cert.note = guardWeight.cert.note.length
			? (guardWeight.cert.note ~ " | folded=" ~ memberConds.length.to!string)
			: ("guard_members=" ~ memberConds.length.to!string);
		guardWeight.recomputeLifecycle();

		// Replace N direct inhibits edges to `target` with 1 consolidated `abstract_guard_N -> target` edge.
		foreach (eid; obsEids)
			g.removeEdge(eid);
		if (targetGuardEdge !is null)
		{
			targetGuardEdge.weight = guardWeight;
			// Collapse any extra sibling abstract guards into this primary guard as well.
			foreach (k; 1 .. existingGuardEdgeIds.length)
			{
				auto extra = g.getEdge(existingGuardEdgeIds[k]);
				if (extra is null) continue;
				targetGuardEdge.weight.cert.mergeFrom(extra.weight.cert);
				g.addEdge(extra.from, guardId, EdgeKind.is_a, extra.weight.clone());
				g.removeEdge(existingGuardEdgeIds[k]);
			}
		}
		else
		{
			g.addEdge(guardId, target, EdgeKind.inhibits, guardWeight);
			rep.abstractionsCreated++;
			rep.createdGuardIds ~= guardId;
		}
	}

	// Optional macro-edge compression when engrams are provided.
	if (engrams.length > 0)
	{
		auto comp = compressPaths(g, engrams, minMacroFreq);
		rep.macroEdgesCompiled = comp.macroEdgesCreated;
	}

	// Verify structural degeneracy survived refactoring intact.
	foreach (dp; degeneratePairs)
	{
		size_t afterCount = countDistinctPaths(g, dp.from, dp.to, null, 8, 6);
		if (afterCount >= 2)
			rep.degeneracyPathsPreserved++;
	}

	// Re-measure exception fan-in after refactoring.
	inhibsByTarget = null;
	foreach (eid; g.edgeOrder)
	{
		auto e = g.getEdge(eid);
		if (e !is null && isExceptionEdge(e.kind))
			inhibsByTarget[e.to] ~= eid;
	}
	rep.totalInhibitsAfter = g.countExceptionEdges();
	foreach (target, eids; inhibsByTarget)
	{
		if (eids.length > rep.maxExceptionChainAfter)
			rep.maxExceptionChainAfter = eids.length;
		if (eids.length >= minExceptionBloat)
			rep.bloatedTargetsAfter++;
	}
	return rep;
}

/// Format a double to 2 decimal places without locale surprises.
string format2(double v)
{
	import std.format : format;
	return format("%.2f", v);
}
