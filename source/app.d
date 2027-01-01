module app;

import tgc.gcobj;
import dui.cli_launch : CliLaunchSpec;
import dui.window.cli_launch_window : runCliWithLaunchWindow;

import std.algorithm : canFind, startsWith;
import std.conv : to;
import std.file : exists, mkdirRecurse, write;
import std.json;
import std.path : dirName;
import std.stdio : File; // Input/files only; console output uses prohelp.termout (CO-21..CO-26).
import std.string : split, strip;

import prohelp.config : InterceptConfig;
import prohelp.intercept : interceptHelp;
import prohelp.termout;

import engram_logic;

private immutable string embeddedHelpKdl = import("help.kdl");
private immutable string appVersion = strip(import("VERSION"));

private class UsageException : Exception
{
	this(string msg) { super(msg); }
}

int main(string[] args)
{
	CliLaunchSpec spec;
	spec.toolName = "Engram Logic";
	return runCliWithLaunchWindow(spec, () => runEngramCli(args));
}

int runEngramCli(string[] args)
{
	if (args.length >= 2 && (args[1] == "--version" || args[1] == "-V"))
	{
		writeln(appVersion);
		return 0;
	}

	auto helpCfg = InterceptConfig.fromContent(embeddedHelpKdl, "help.kdl").withVersion(appVersion);
	auto helpResult = interceptHelp(args, helpCfg);
	if (helpResult.consumed)
		return helpResult.exitCode;

	try
	{
		return runCli(args);
	}
	catch (UsageException e)
	{
		stderr.writeln("engram-logic: ", e.msg);
		return 2;
	}
	catch (Exception e)
	{
		stderr.writeln("engram-logic: ", e.msg);
		return 1;
	}
}

private int runCli(string[] args)
{
	if (args.length < 2)
		throw new UsageException("missing subcommand (run 'engram-logic help')");

	string cmd = args[1];
	string[] rest = args[2 .. $];
	bool jsonOut = hasFlag(rest, "--json");

	switch (cmd)
	{
	case "version":
		if (jsonOut)
		{
			JSONValue j = JSONValue.emptyObject;
			j["name"] = "engram-logic";
			j["version"] = appVersion;
			writeln(j.toPrettyString());
		}
		else
		{
			writeln(appVersion);
		}
		return 0;

	case "index":
		return cmdIndex(rest, jsonOut);

	case "query":
		return cmdQuery(rest, jsonOut);

	case "verify":
		return cmdVerify(rest, jsonOut);

	case "revise":
		return cmdRevise(rest, jsonOut);

	case "refactor":
		return cmdRefactor(rest, jsonOut);

	case "bench":
		return cmdBench(rest, jsonOut);

	default:
		throw new UsageException("unknown subcommand '" ~ cmd ~ "' (run 'engram-logic help')");
	}
}

private int cmdIndex(string[] args, bool jsonOut)
{
	auto pos = collectPositionals(args, ["--out"]);
	if (pos.length != 1)
		throw new UsageException("usage: engram-logic index <dir> [--out FILE] [--json]");

	string dirPath = pos[0];
	string outPath = getOpt(args, "--out", "");

	IndexStats stats;
	auto g = indexDirectory(dirPath, stats);

	if (outPath.length)
	{
		ensureParentDir(outPath);
		write(outPath, g.serializeJson(true) ~ "\n");
	}

	if (jsonOut)
	{
		JSONValue j = JSONValue.emptyObject;
		j["directory"] = dirPath;
		j["output"] = outPath;
		j["filesScanned"] = cast(long) stats.filesScanned;
		j["dFiles"] = cast(long) stats.dFiles;
		j["tsJsFiles"] = cast(long) stats.tsJsFiles;
		j["jsonFiles"] = cast(long) stats.jsonFiles;
		j["nodes"] = cast(long) stats.nodesAdded;
		j["edges"] = cast(long) stats.edgesAdded;
		if (!outPath.length)
			j["graph"] = g.toJson();
		writeln(j.toPrettyString());
	}
	else
	{
		writeln("Indexed ", dirPath, ": ", stats.filesScanned, " file(s) (D=", stats.dFiles,
			", TS/JS=", stats.tsJsFiles, ", JSON=", stats.jsonFiles, "), ",
			stats.nodesAdded, " nodes, ", stats.edgesAdded, " edges");
		if (outPath.length)
			writeln("Wrote graph: ", outPath);
	}
	return 0;
}

private int cmdQuery(string[] args, bool jsonOut)
{
	auto pos = collectPositionals(args, ["--from", "--context"]);
	if (pos.length != 2)
		throw new UsageException("usage: engram-logic query <graph> \"<target>\" [--from NODE] [--context k=v,...] [--json]");

	auto g = PropertyGraph.loadFromFile(pos[0]);
	string target = pos[1];
	string fromNode = getOpt(args, "--from", "");
	string ctxRaw = getOpt(args, "--context", "");
	string[] ctx;
	if (ctxRaw.length)
		foreach (part; ctxRaw.split(','))
		{
			auto t = part.strip();
			if (t.length) ctx ~= t;
		}

	auto qr = queryTarget(g, target, ctx, fromNode);
	if (jsonOut)
	{
		JSONValue j = JSONValue.emptyObject;
		j["proved"] = qr.proved;
		j["inhibited"] = qr.inhibited;
		j["cycleDetected"] = qr.cycleDetected;
		j["needsProposerHandoff"] = qr.needsProposerHandoff;
		j["startNode"] = qr.startNode;
		j["targetNode"] = qr.targetNode;
		j["semiringScore"] = qr.semiringScore;
		j["combinedDegeneracyScore"] = qr.combinedDegeneracyScore;
		j["effectiveLifecycle"] = lifecycleName(qr.effectiveLifecycle);
		j["backupPathCount"] = cast(long) qr.backupPaths.length;
		j["inhibitingEdges"] = stringArrayToJson(qr.inhibitingEdges);
		j["missingConditions"] = stringArrayToJson(qr.missingConditions);
		j["validatedConditions"] = stringArrayToJson(qr.validatedConditions);
		j["nodesVisited"] = cast(long) qr.nodesVisited;
		j["edgesVisited"] = cast(long) qr.edgesVisited;
		JSONValue[] stepsArr;
		foreach (ref st; qr.steps)
		{
			JSONValue js = JSONValue.emptyObject;
			js["edgeId"] = st.edgeId;
			js["from"] = st.from;
			js["to"] = st.to;
			js["kind"] = edgeKindName(st.kind);
			js["isMacro"] = st.isMacro;
			js["edgeReliability"] = st.edgeReliability;
			js["lifecycle"] = lifecycleName(st.lifecycle);
			js["ruleLabel"] = st.ruleLabel;
			stepsArr ~= js;
		}
		j["steps"] = JSONValue(stepsArr);
		writeln(j.toPrettyString());
	}
	else
	{
		writeln("Target: ", qr.targetNode, " | proved=", qr.proved, " inhibited=", qr.inhibited,
			" cycle=", qr.cycleDetected, " lifecycle=", lifecycleName(qr.effectiveLifecycle),
			" score=", format2(qr.semiringScore), " backups=", qr.backupPaths.length);
		foreach (ref st; qr.steps)
			writeln("  ", st.from, " --(", edgeKindName(st.kind), (st.isMacro ? ",macro" : ""), ")--> ", st.to,
				" [", st.edgeId, ", rel=", format2(st.edgeReliability), "]");
		if (qr.inhibitingEdges.length)
			writeln("  inhibitors: ", qr.inhibitingEdges);
	}
	return 0;
}

private int cmdVerify(string[] args, bool jsonOut)
{
	auto pos = collectPositionals(args, ["--engram"]);
	if (pos.length != 1)
		throw new UsageException("usage: engram-logic verify <graph> --engram <file> [--json]");

	string engramPath = getOpt(args, "--engram", "");
	if (!engramPath.length)
		throw new UsageException("verify requires --engram <file>");

	auto g = PropertyGraph.loadFromFile(pos[0]);
	auto eng = EngramStore.loadFile(engramPath);
	auto fl = localizeFault(g, eng);

	if (jsonOut)
	{
		JSONValue j = JSONValue.emptyObject;
		j["engramId"] = eng.id;
		j["diverging"] = fl.diverging;
		j["partialObservability"] = fl.partialObservability;
		j["primarySuspectId"] = fl.primarySuspectId;
		j["confidence"] = fl.confidence;
		j["explanation"] = fl.explanation;
		j["recommendedProbes"] = stringArrayToJson(fl.recommendedProbes);
		JSONValue[] sArr;
		foreach (ref sr; fl.rankedSuspects)
		{
			JSONValue js = JSONValue.emptyObject;
			js["targetId"] = sr.targetId;
			js["isEdge"] = sr.isEdge;
			js["from"] = sr.from;
			js["to"] = sr.to;
			js["score"] = sr.score;
			js["reason"] = sr.reason;
			sArr ~= js;
		}
		j["rankedSuspects"] = JSONValue(sArr);
		writeln(j.toPrettyString());
	}
	else
	{
		writeln(fl.explanation);
		if (fl.primarySuspectId.length)
			writeln("  primary suspect: ", fl.primarySuspectId, " (confidence=", format2(fl.confidence),
				", partial=", fl.partialObservability, ")");
		if (fl.recommendedProbes.length)
			writeln("  recommended probes: ", fl.recommendedProbes);
	}
	return fl.diverging ? 1 : 0;
}

private int cmdRevise(string[] args, bool jsonOut)
{
	auto pos = collectPositionals(args, ["--engrams", "--out", "--proposer", "--min-support", "--min-macro"]);
	if (pos.length != 1)
		throw new UsageException("usage: engram-logic revise <graph> --engrams <dir> [--out FILE] [--proposer offline|openai] [--json]");

	string engramsDir = getOpt(args, "--engrams", "");
	if (!engramsDir.length)
		throw new UsageException("revise requires --engrams <dir>");

	string outPath = getOpt(args, "--out", pos[0]);
	string proposerKind = getOpt(args, "--proposer", "offline");
	uint minSupport = cast(uint) getIntOpt(args, "--min-support", 2);
	uint minMacro = cast(uint) getIntOpt(args, "--min-macro", 3);

	auto g = PropertyGraph.loadFromFile(pos[0]);
	auto store = EngramStore.loadDir(engramsDir);

	IHypothesisProposer proposer;
	if (proposerKind == "offline")
		proposer = new DeterministicFeatureProposer();
	else if (proposerKind == "openai")
		proposer = new OpenAICompatibleProposer();
	else
		throw new UsageException("unknown --proposer '" ~ proposerKind ~ "' (expected offline or openai)");

	auto cons = consolidateEngrams(g, store.engrams, minSupport);
	auto comp = compressPaths(g, store.engrams, minMacro);

	JSONValue[] patchesArr;
	size_t patchesApplied = 0;
	size_t latentMinted = 0;

	foreach (ref eng; store.engrams)
	{
		if (eng.finalOutcome) continue;
		auto fl = localizeFault(g, eng, store.engrams);
		if (!fl.diverging || !fl.primarySuspectId.length) continue;
		// Resolve node-ID suspects (e.g. from node-level assertions) to a matching edge on the engram path.
		string targetId = fl.primarySuspectId;
		if (!fl.primaryIsEdge && eng.pathNodeIds.length >= 2)
		{
			for (size_t i = 0; i + 1 < eng.pathNodeIds.length; i++)
			{
				if (eng.pathNodeIds[i + 1] == fl.primarySuspectId || eng.pathNodeIds[i] == fl.primarySuspectId)
				{
					foreach (eid; g.outgoingIds(eng.pathNodeIds[i]))
					{
						auto ce = g.getEdge(eid);
						if (ce !is null && ce.to == eng.pathNodeIds[i + 1] && isTraversableInferenceEdge(ce.kind))
						{
							targetId = eid;
							break;
						}
					}
					if (targetId != fl.primarySuspectId) break;
				}
			}
		}

		auto ge = g.getEdge(targetId);
		if (ge !is null)
			recordEdgeOutcome(g, targetId, eng.id, false, eng.contextSubgraph);

		Engram[] passTouching;
		Engram[] failTouching;
		foreach (ref he; store.engrams)
		{
			bool touches = he.id == eng.id
				|| he.pathEdgeIds.canFind(targetId)
				|| he.pathNodeIds.canFind(fl.primarySuspectId)
				|| (ge !is null && he.pathNodeIds.canFind(ge.from) && he.pathNodeIds.canFind(ge.to));
			if (!touches) continue;
			if (he.finalOutcome)
				passTouching ~= he;
			else
			{
				string[] fired;
				if (he.id == eng.id || ge is null || !isEdgeInhibited(g, *ge, he.contextSubgraph, fired))
					failTouching ~= he;
			}
		}
		auto patch = proposer.propose(g, passTouching, failTouching,
			targetId, ge !is null ? ge.from : "", ge !is null ? ge.to : "");
		bool applied = applyPatch(g, patch, failTouching, passTouching);
		if (applied) patchesApplied++;
		if (patch.mintedLatentNodeId.length) latentMinted++;

		JSONValue jp = JSONValue.emptyObject;
		jp["engramId"] = eng.id;
		jp["suspect"] = fl.primarySuspectId;
		jp["partialObservability"] = fl.partialObservability;
		jp["proposer"] = patch.proposerName;
		jp["unavailable"] = patch.unavailable;
		jp["kind"] = patch.kind.to!string;
		jp["applied"] = applied;
		jp["conditionNodeId"] = patch.conditionNodeId;
		jp["mintedLatentNodeId"] = patch.mintedLatentNodeId;
		jp["rationale"] = patch.rationale;
		patchesArr ~= jp;
	}

	ensureParentDir(outPath);
	write(outPath, g.serializeJson(true) ~ "\n");

	if (jsonOut)
	{
		JSONValue j = JSONValue.emptyObject;
		j["output"] = outPath;
		j["engramsLoaded"] = cast(long) store.engrams.length;
		j["rulesPromoted"] = cast(long) cons.rulesPromoted;
		j["rulesMarkedMaybe"] = cast(long) cons.rulesMarkedMaybe;
		j["rulesContested"] = cast(long) cons.rulesContested;
		j["macroEdgesCreated"] = cast(long) comp.macroEdgesCreated;
		j["patchesApplied"] = cast(long) patchesApplied;
		j["latentNodesMinted"] = cast(long) latentMinted;
		j["patches"] = JSONValue(patchesArr);
		writeln(j.toPrettyString());
	}
	else
	{
		writeln("Revised ", outPath, " from ", store.engrams.length, " engram(s): promoted=", cons.rulesPromoted,
			" maybe=", cons.rulesMarkedMaybe, " contested=", cons.rulesContested,
			" macros=", comp.macroEdgesCreated, " patches=", patchesApplied,
			" latent_minted=", latentMinted);
	}
	return 0;
}

private int cmdRefactor(string[] args, bool jsonOut)
{
	auto pos = collectPositionals(args, ["--out", "--min-bloat"]);
	if (pos.length != 1)
		throw new UsageException("usage: engram-logic refactor <graph> [--out FILE] [--min-bloat N] [--json]");

	string outPath = getOpt(args, "--out", pos[0]);
	uint minBloat = cast(uint) getIntOpt(args, "--min-bloat", 3);

	auto g = PropertyGraph.loadFromFile(pos[0]);
	auto rep = wakeSleepRefactor(g, minBloat);
	ensureParentDir(outPath);
	write(outPath, g.serializeJson(true) ~ "\n");

	if (jsonOut)
	{
		JSONValue j = JSONValue.emptyObject;
		j["output"] = outPath;
		j["totalInhibitsBefore"] = cast(long) rep.totalInhibitsBefore;
		j["totalInhibitsAfter"] = cast(long) rep.totalInhibitsAfter;
		j["bloatedTargetsBefore"] = cast(long) rep.bloatedTargetsBefore;
		j["bloatedTargetsAfter"] = cast(long) rep.bloatedTargetsAfter;
		j["maxExceptionChainBefore"] = cast(long) rep.maxExceptionChainBefore;
		j["maxExceptionChainAfter"] = cast(long) rep.maxExceptionChainAfter;
		j["duplicatesMerged"] = cast(long) rep.duplicatesMerged;
		j["abstractionsCreated"] = cast(long) rep.abstractionsCreated;
		j["degeneracyPathsPreserved"] = cast(long) rep.degeneracyPathsPreserved;
		j["provenanceCertificatesPreserved"] = cast(long) rep.provenanceCertificatesPreserved;
		j["createdGuardIds"] = stringArrayToJson(rep.createdGuardIds);
		writeln(j.toPrettyString());
	}
	else
	{
		writeln("Refactored ", outPath, ": inhibits ", rep.totalInhibitsBefore, " -> ", rep.totalInhibitsAfter,
			", max fan-in ", rep.maxExceptionChainBefore, " -> ", rep.maxExceptionChainAfter,
			", guards created=", rep.abstractionsCreated, ", dupes merged=", rep.duplicatesMerged,
			", degeneracy preserved=", rep.degeneracyPathsPreserved);
	}
	return 0;
}

private int cmdBench(string[] args, bool jsonOut)
{
	size_t mutations = cast(size_t) getIntOpt(args, "--mutations", 50);
	ulong seed = cast(ulong) getIntOpt(args, "--seed", 20261230);
	if (mutations == 0)
		throw new UsageException("--mutations must be >= 1");

	auto rep = runBenchmark(mutations, seed);
	if (jsonOut)
	{
		writeln(rep.serializeJson(true));
	}
	else
	{
		writeln("Benchmark: ", rep.mutationCount, " sequential mutations (fixture AST: ",
			rep.indexedFixtureNodes, " nodes, ", rep.indexedFixtureEdges, " edges)");
		writeln("  engram-logic:            reg=", format2(rep.engramLogic.regressionRate * 100), "%",
			" top1=", format2(rep.engramLogic.faultLocalizationTop1 * 100), "%",
			" top3=", format2(rep.engramLogic.faultLocalizationTop3 * 100), "%",
			" edits=", format2(rep.engramLogic.meanConvergenceEdits),
			" nodes=", format2(rep.engramLogic.meanNodesRead),
			" tok=", format2(rep.engramLogic.meanEstimatedTokens));
		writeln("  stateless-context-slice: reg=", format2(rep.baseline.regressionRate * 100), "%",
			" top1=", format2(rep.baseline.faultLocalizationTop1 * 100), "%",
			" top3=", format2(rep.baseline.faultLocalizationTop3 * 100), "%",
			" edits=", format2(rep.baseline.meanConvergenceEdits),
			" nodes=", format2(rep.baseline.meanNodesRead),
			" tok=", format2(rep.baseline.meanEstimatedTokens));
		writeln("  graph health: max inhibits fan-in ",
			rep.graphHealth.maxExceptionChainBeforeRefactor, " -> ",
			rep.graphHealth.maxExceptionChainAfterRefactor,
			", abstractions=", rep.graphHealth.abstractionsCreated,
			", latent_nodes=", rep.graphHealth.latentNodesMinted,
			", macros_compiled=", rep.graphHealth.macroEdgesCompiled,
			", macros_rolled_back=", rep.graphHealth.macroEdgesRolledBack,
			", degeneracy_preserved=", rep.graphHealth.degeneracyPathsPreserved);
		foreach (t; rep.tradeoffs)
			writeln("  * ", t);
	}
	return 0;
}

private bool hasFlag(string[] args, string flag)
{
	foreach (a; args)
		if (a == flag) return true;
	return false;
}

private string getOpt(string[] args, string key, string fallback)
{
	for (size_t i = 0; i < args.length; i++)
	{
		if (args[i] == key && i + 1 < args.length)
			return args[i + 1];
		if (args[i].startsWith(key ~ "="))
			return args[i][key.length + 1 .. $];
	}
	return fallback;
}

private long getIntOpt(string[] args, string key, long fallback)
{
	string v = getOpt(args, key, "");
	if (!v.length) return fallback;
	try { return v.to!long; }
	catch (Exception) { throw new UsageException("invalid integer for " ~ key ~ ": " ~ v); }
}

private string[] collectPositionals(string[] args, string[] valueOpts)
{
	string[] pos;
	for (size_t i = 0; i < args.length; i++)
	{
		string a = args[i];
		if (a == "--json") continue;
		bool matchedValOpt = false;
		foreach (vo; valueOpts)
		{
			if (a == vo)
			{
				i++; // Skip value.
				matchedValOpt = true;
				break;
			}
			if (a.startsWith(vo ~ "="))
			{
				matchedValOpt = true;
				break;
			}
		}
		if (matchedValOpt) continue;
		if (a.startsWith("--"))
			throw new UsageException("unknown flag '" ~ a ~ "'");
		pos ~= a;
	}
	return pos;
}

private void ensureParentDir(string filePath)
{
	auto d = dirName(filePath);
	if (d.length && d != "." && !exists(d))
		mkdirRecurse(d);
}

version (unittest)
{
	unittest
	{
		import std.file : exists;
		import std.math : isNaN;
		import std.process : environment;

		// 1. AST parsing over real D, TypeScript, and JSON fixtures + JSON round-trip
		IndexStats istats;
		assert(exists("fixtures/sample-app"), "fixtures/sample-app must exist when running tests");
		auto fg = indexDirectory("fixtures/sample-app", istats);
		assert(istats.dFiles == 3, "expected 3 D files");
		assert(istats.tsJsFiles == 2, "expected 2 TS files");
		assert(istats.jsonFiles == 1, "expected 1 JSON fixture");
		bool sawCalls, sawImports, sawInherits, sawImplements, sawMutates, sawDepends, sawPartOf, sawRequires;
		foreach (eid; fg.edgeOrder)
		{
			auto e = fg.getEdge(eid);
			if (e is null) continue;
			if (e.kind == EdgeKind.calls) sawCalls = true;
			if (e.kind == EdgeKind.imports) sawImports = true;
			if (e.kind == EdgeKind.inherits_from) sawInherits = true;
			if (e.kind == EdgeKind.implements) sawImplements = true;
			if (e.kind == EdgeKind.mutates) sawMutates = true;
			if (e.kind == EdgeKind.depends_on) sawDepends = true;
			if (e.kind == EdgeKind.part_of) sawPartOf = true;
			if (e.kind == EdgeKind.requires) sawRequires = true;
		}
		assert(sawCalls && sawImports && sawInherits && sawImplements && sawMutates && sawDepends && sawPartOf && sawRequires,
			"indexer must emit all Layer 1 AST and ontology/causal edge kinds");

		auto roundTripped = PropertyGraph.fromJson(parseJSON(fg.serializeJson(false)));
		assert(roundTripped.nodeOrder.length == fg.nodeOrder.length);
		assert(roundTripped.edgeOrder.length == fg.edgeOrder.length);

		// 2. Defeasible override (`normally X unless Y` via `inhibits`/`blocks`)
		auto g = new PropertyGraph();
		SemiringWeight w;
		w.corroborations = 3;
		w.cert.addCondition("env=linux");
		w.recomputeLifecycle();
		assert(w.lifecycle == RuleLifecycle.verified_rule);
		auto eAB = g.addEdge("fn:A", "fn:B", EdgeKind.calls, w, "rule_ab");
		g.addEdge("fn:B", "fn:C", EdgeKind.produces, w, "rule_bc");
		auto qNormal = queryPath(g, "fn:A", "fn:C", ["env=linux"]);
		assert(qNormal.proved && !qNormal.inhibited && qNormal.steps.length == 2);
		g.addEdge("cond:env=windows", "rule_ab", EdgeKind.inhibits, w);
		auto qInhib = queryPath(g, "fn:A", "fn:C", ["env=windows"]);
		assert(!qInhib.proved && qInhib.inhibited && qInhib.inhibitingEdges.length == 1);

		// 3. Cycle safety
		auto cg = new PropertyGraph();
		cg.addEdge("fn:X", "fn:Y", EdgeKind.calls);
		cg.addEdge("fn:Y", "fn:Z", EdgeKind.calls);
		cg.addEdge("fn:Z", "fn:X", EdgeKind.calls);
		cg.ensureNode("fn:MISSING_TARGET", NodeKind.fn_, "MISSING_TARGET");
		auto cqr = queryPath(cg, "fn:X", "fn:MISSING_TARGET");
		assert(!cqr.proved && cqr.cycleDetected);

		// 4. Provenance semiring lifecycle transitions & non-deletion of conditions
		auto sg = new PropertyGraph();
		SemiringWeight sw;
		sw.corroborations = 1;
		sw.promotionThreshold = 2;
		sw.contradictionThreshold = 2;
		sw.cert.addCondition("initial_scope");
		sw.recomputeLifecycle();
		assert(sw.lifecycle == RuleLifecycle.maybe_rule);
		auto se = sg.addEdge("fn:S1", "fn:S2", EdgeKind.causes, sw);
		assert(!recordEdgeOutcome(sg, se, "ep1", true, ["env=linux"]));
		assert(sg.getEdge(se).weight.lifecycle == RuleLifecycle.verified_rule);
		assert(sg.getEdge(se).weight.cert.validatedConditions.canFind("initial_scope"));
		assert(sg.getEdge(se).weight.cert.validatedConditions.canFind("env=linux"));
		assert(!recordEdgeOutcome(sg, se, "ep2", false, ["env=windows"]));
		assert(recordEdgeOutcome(sg, se, "ep3", false, ["env=windows"]));
		assert(sg.getEdge(se).weight.lifecycle == RuleLifecycle.contested_hypothesis);
		// Original supporting condition must never be dropped on contradiction or promotion.
		assert(sg.getEdge(se).weight.cert.validatedConditions.canFind("initial_scope"));
		assert(sg.getEdge(se).weight.cert.supportingEngrams.canFind("ep1"));

		// 5. Engram consolidation (recurring motif -> promoted rule; conflicting motif stays contested/maybe)
		auto eg = new PropertyGraph();
		auto e1 = eg.addEdge("fn:P", "fn:Q", EdgeKind.calls);
		auto e2 = eg.addEdge("fn:Q", "fn:R", EdgeKind.calls);
		auto e3 = eg.addEdge("fn:R", "fn:S", EdgeKind.produces);
		Engram[] es;
		foreach (k; 0 .. 3)
		{
			Engram en;
			en.id = "ok_" ~ k.to!string;
			en.contextSubgraph = ["env=linux", "tier=prod"];
			en.pathNodeIds = ["fn:P", "fn:Q", "fn:R", "fn:S"];
			en.pathEdgeIds = [e1, e2, e3];
			en.finalOutcome = true;
			es ~= en;
		}
		auto engRoundTrip = Engram.fromJson(parseJSON(es[0].serializeJson(false)));
		assert(engRoundTrip.id == es[0].id && engRoundTrip.pathEdgeIds == es[0].pathEdgeIds);
		auto consRep = consolidateEngrams(eg, es, 2);
		assert(consRep.rulesPromoted >= 3);
		assert(eg.getEdge(e1).weight.cert.validatedConditions.canFind("env=linux"));

		// 6. Macro-edge compression & lossless rollback
		auto compRep = compressPaths(eg, es, 3);
		assert(compRep.macroEdgesCreated == 1);
		string mid = compRep.createdMacroIds[0];
		auto macroQ = queryPath(eg, "fn:P", "fn:S", ["env=linux"]);
		assert(macroQ.proved && macroQ.steps.length == 1 && macroQ.steps[0].isMacro);
		string[] retained;
		assert(rollbackMacroEdge(eg, mid, retained));
		assert(retained.length == 3);
		auto primQ = queryPath(eg, "fn:P", "fn:S", ["env=linux"]);
		assert(primQ.proved && primQ.steps.length == 3 && !primQ.steps[0].isMacro);

		// 7. Fault localization: exact with probes vs honest ranked suspect set under partial observability
		Engram obsFail;
		obsFail.id = "obs_fail";
		obsFail.pathEdgeIds = [e1, e2, e3];
		obsFail.finalOutcome = false;
		obsFail.observedIntermediateAssertions = [
			IntermediateAssertion(e1, true, true, true, "ok"),
			IntermediateAssertion(e2, true, false, true, "boom"),
			IntermediateAssertion(e3, true, false, false, "skipped")
		];
		auto exactFl = localizeFault(eg, obsFail, es);
		assert(exactFl.diverging && !exactFl.partialObservability && exactFl.primarySuspectId == e2 && exactFl.confidence == 1.0);

		Engram partialFail;
		partialFail.id = "partial_fail";
		partialFail.pathEdgeIds = [e1, e2, e3];
		partialFail.finalOutcome = false;
		partialFail.observedIntermediateAssertions = [
			IntermediateAssertion(e1, true, false, false, "unobserved"),
			IntermediateAssertion(e2, true, false, false, "unobserved"),
			IntermediateAssertion(e3, true, false, true, "terminal_fail")
		];
		auto partFl = localizeFault(eg, partialFail, es);
		assert(partFl.diverging && partFl.partialObservability && partFl.rankedSuspects.length == 3);
		assert(partFl.recommendedProbes.length >= 1);

		// 8. Proposer: observable separator -> inhibits; unseparated conflict -> anonymous latent_state_N minting
		auto prop = new DeterministicFeatureProposer();
		Engram obsCondFail = obsFail.clone();
		obsCondFail.contextSubgraph = ["env=linux", "tier=prod", "empty_batch=true"];
		auto pObs = prop.propose(eg, es, [obsCondFail], e2, "fn:Q", "fn:R");
		assert(pObs.kind == PatchKind.inhibits_exception && pObs.separatingFeatures == ["empty_batch=true"]);
		assert(applyPatch(eg, pObs, [obsCondFail], es));

		Engram hiddenFail = obsFail.clone();
		hiddenFail.id = "hidden_fail";
		hiddenFail.contextSubgraph = ["env=linux", "tier=prod"]; // Identical observable features!
		auto pLatent = prop.propose(eg, es, [hiddenFail], e2, "fn:Q", "fn:R");
		assert(pLatent.kind == PatchKind.latent_node_split);
		assert(applyPatch(eg, pLatent, [hiddenFail], es));
		assert(pLatent.mintedLatentNodeId.startsWith("latent_state_"));
		auto ln = eg.getNode(pLatent.mintedLatentNodeId);
		assert(ln !is null && ln.kind == NodeKind.latent_concept && ln.isAnonymous && ln.label.length == 0);
		assert(pLatent.experiment.probeConditions.length > 0);

		// OpenAI-compatible proposer reports unavailable honestly when env vars are unset.
		if (environment.get("ENGRAM_LOGIC_API_KEY", "").length == 0)
		{
			auto llm = new OpenAICompatibleProposer();
			auto lp = llm.propose(eg, es, [hiddenFail], e2, "fn:Q", "fn:R");
			assert(lp.unavailable);
		}

		// 9. Wake-sleep refactoring compresses exception bloat & preserves structural degeneracy
		auto rg = new PropertyGraph();
		rg.addEdge("fn:Start", "fn:Mid1", EdgeKind.calls);
		rg.addEdge("fn:Mid1", "fn:End", EdgeKind.produces);
		rg.addEdge("fn:Start", "fn:Mid2", EdgeKind.calls);
		rg.addEdge("fn:Mid2", "fn:End", EdgeKind.produces);
		assert(countDistinctPaths(rg, "fn:Start", "fn:End") == 2);
		auto targetE = rg.addEdge("fn:End", "fn:Sink", EdgeKind.produces, SemiringWeight.init, "sink_rule");
		foreach (k; 0 .. 4)
		{
			SemiringWeight iw;
			iw.cert.addCondition("fs=bad_" ~ k.to!string);
			rg.addEdge("cond:fs=bad_" ~ k.to!string, "sink_rule", EdgeKind.inhibits, iw);
		}
		// Add one duplicate inhibitor to test dedup certificate merging.
		SemiringWeight dupW;
		dupW.cert.addCondition("dup_extra");
		rg.addEdge("cond:fs=bad_0", "sink_rule", EdgeKind.inhibits, dupW, "", null, "", true);
		auto rrep = wakeSleepRefactor(rg, 3);
		assert(rrep.duplicatesMerged == 1);
		assert(rrep.abstractionsCreated == 1);
		assert(rrep.maxExceptionChainBefore == 5 && rrep.maxExceptionChainAfter == 1);
		assert(rrep.degeneracyPathsPreserved >= 1);
		assert(countDistinctPaths(rg, "fn:Start", "fn:End") == 2);
		// Compressed `abstract_guard_N` must STILL inhibit matching contexts during live queries!
		auto qBlocked = queryPath(rg, "fn:End", "fn:Sink", ["fs=bad_2"]);
		assert(!qBlocked.proved && qBlocked.inhibited);
		auto qAllowed = queryPath(rg, "fn:End", "fn:Sink", ["fs=ext4"]);
		assert(qAllowed.proved && targetE.length > 0);

		// 10. 50-mutation benchmark deterministic execution & non-NaN honest metrics
		auto b1 = runBenchmark(50, 20261230UL);
		auto b2 = runBenchmark(50, 20261230UL);
		assert(b1.mutationCount == 50);
		assert(b1.indexedFixtureNodes > 0 && b1.indexedFixtureEdges > 0);
		assert(!isNaN(b1.engramLogic.regressionRate) && !isNaN(b1.baseline.regressionRate));
		assert(b1.engramLogic.regressionRate == b2.engramLogic.regressionRate);
		assert(b1.engramLogic.faultLocTop1Hits == b2.engramLogic.faultLocTop1Hits);
		assert(b1.graphHealth.latentNodesMinted > 0);
		assert(b1.graphHealth.abstractionsCreated > 0);
		assert(b1.graphHealth.degeneracyPathsPreserved >= 1);
		assert(b1.tradeoffs.length >= 3);
	}
}
