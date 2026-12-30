module engram_logic.engram;

import std.algorithm : canFind, sort;
import std.conv : to;
import std.file : dirEntries, exists, isDir, readText, SpanMode, write;
import std.json;
import std.path : extension;
import std.string : toLower;

import engram_logic.graph;
import engram_logic.solver;

/// Expected vs observed assertion at a node or edge along an engram traversal.
struct IntermediateAssertion
{
	string nodeOrEdgeId;
	bool expected = true;
	bool observed = true;
	/// Explicit observability flag: false when no runtime probe/test observed this intermediate state.
	bool isObserved = true;
	string detail;

	IntermediateAssertion clone() const
	{
		return IntermediateAssertion(nodeOrEdgeId, expected, observed, isObserved, detail);
	}
}

/// Re-playable episodic subgraph traversal trace.
struct Engram
{
	string id;
	/// Active context nodes and `key=value` facts observed during this episode.
	string[] contextSubgraph;
	string[] pathNodeIds;
	string[] pathEdgeIds;
	string action;
	IntermediateAssertion[] observedIntermediateAssertions;
	bool finalOutcome = true;
	string timestamp;
	string[] tags;

	Engram clone() const
	{
		Engram c;
		c.id = id;
		c.contextSubgraph = contextSubgraph.dup;
		c.pathNodeIds = pathNodeIds.dup;
		c.pathEdgeIds = pathEdgeIds.dup;
		c.action = action;
		foreach (a; observedIntermediateAssertions)
			c.observedIntermediateAssertions ~= a.clone();
		c.finalOutcome = finalOutcome;
		c.timestamp = timestamp;
		c.tags = tags.dup;
		return c;
	}

	JSONValue toJson() const
	{
		JSONValue root = JSONValue.emptyObject;
		root["schema"] = "engram-logic.engram.v1";
		root["id"] = id;
		root["contextSubgraph"] = stringArrayToJson(contextSubgraph);
		root["pathNodeIds"] = stringArrayToJson(pathNodeIds);
		root["pathEdgeIds"] = stringArrayToJson(pathEdgeIds);
		root["action"] = action;
		root["finalOutcome"] = finalOutcome;
		root["timestamp"] = timestamp;
		root["tags"] = stringArrayToJson(tags);

		JSONValue[] arr;
		foreach (a; observedIntermediateAssertions)
		{
			JSONValue ja = JSONValue.emptyObject;
			ja["nodeOrEdgeId"] = a.nodeOrEdgeId;
			ja["expected"] = a.expected;
			ja["observed"] = a.observed;
			ja["isObserved"] = a.isObserved;
			ja["detail"] = a.detail;
			arr ~= ja;
		}
		root["observedIntermediateAssertions"] = JSONValue(arr);
		return root;
	}

	string serializeJson(bool pretty = true) const
	{
		auto jv = toJson();
		return pretty ? jv.toPrettyString() : jv.toString();
	}

	static Engram fromJson(const JSONValue root)
	{
		if (root.type != JSONType.object)
			throw new Exception("Engram JSON must be an object.");
		Engram e;
		e.id = getStr(root, "id");
		e.contextSubgraph = getStrArray(root, "contextSubgraph");
		e.pathNodeIds = getStrArray(root, "pathNodeIds");
		e.pathEdgeIds = getStrArray(root, "pathEdgeIds");
		e.action = getStr(root, "action");
		e.finalOutcome = getBool(root, "finalOutcome", true);
		e.timestamp = getStr(root, "timestamp");
		e.tags = getStrArray(root, "tags");

		if (auto arr = "observedIntermediateAssertions" in root)
		{
			if (arr.type == JSONType.array)
			{
				foreach (ja; arr.array)
				{
					IntermediateAssertion a;
					a.nodeOrEdgeId = getStr(ja, "nodeOrEdgeId");
					a.expected = getBool(ja, "expected", true);
					a.observed = getBool(ja, "observed", true);
					a.isObserved = getBool(ja, "isObserved", true);
					a.detail = getStr(ja, "detail");
					e.observedIntermediateAssertions ~= a;
				}
			}
		}
		return e;
	}
}

/// Collection of episodic engrams with persistence helpers.
class EngramStore
{
	Engram[] engrams;

	void record(Engram e)
	{
		foreach (i, ref existing; engrams)
		{
			if (existing.id == e.id)
			{
				existing = e.clone();
				return;
			}
		}
		engrams ~= e.clone();
	}

	Engram[] byOutcome(bool outcome) const
	{
		Engram[] outArr;
		foreach (ref e; engrams)
			if (e.finalOutcome == outcome)
				outArr ~= e.clone();
		return outArr;
	}

	static Engram loadFile(string path)
	{
		auto raw = readText(path);
		return Engram.fromJson(parseJSON(raw));
	}

	static void saveFile(string path, ref const Engram e)
	{
		write(path, e.serializeJson(true) ~ "\n");
	}

	static EngramStore loadDir(string dirPath)
	{
		if (!exists(dirPath) || !isDir(dirPath))
			throw new Exception("Engrams directory does not exist: " ~ dirPath);
		auto store = new EngramStore();
		string[] files;
		foreach (entry; dirEntries(dirPath, SpanMode.depth))
		{
			if (entry.isFile && extension(entry.name).toLower() == ".json")
				files ~= entry.name;
		}
		files.sort();
		foreach (fpath; files)
		{
			auto raw = readText(fpath);
			auto parsed = parseJSON(raw);
			if (parsed.type == JSONType.array)
			{
				foreach (item; parsed.array)
					store.record(Engram.fromJson(item));
			}
			else
			{
				store.record(Engram.fromJson(parsed));
			}
		}
		return store;
	}
}

/// Summary of offline engram-to-rule consolidation.
struct ConsolidationReport
{
	size_t engramsInspected;
	size_t candidateMotifs;
	size_t rulesPromoted;
	size_t rulesMarkedMaybe;
	size_t rulesContested;
	string[] createdRuleEdgeIds;
}

/// Offline consolidation: promote recurring motifs across independent engrams into rules carrying provenance certificates.
ConsolidationReport consolidateEngrams(PropertyGraph g, const(Engram)[] engrams, uint minSupport = 2)
{
	ConsolidationReport report;
	report.engramsInspected = engrams.length;

	struct MotifStats
	{
		string from;
		string to;
		string[] passEngrams;
		string[] failEngrams;
		string[] sharedConditions;
		bool sharedInitialized;
		string[] allObservedConditions;
	}

	MotifStats[string] motifs;

	foreach (ref eng; engrams)
	{
		// Extract unique adjacent node pairs along the engram traversal.
		string[] pairsSeen;
		for (size_t i = 0; i + 1 < eng.pathNodeIds.length; i++)
		{
			string key = eng.pathNodeIds[i] ~ "->" ~ eng.pathNodeIds[i + 1];
			if (pairsSeen.canFind(key)) continue;
			pairsSeen ~= key;

			if (key !in motifs)
			{
				MotifStats ms;
				ms.from = eng.pathNodeIds[i];
				ms.to = eng.pathNodeIds[i + 1];
				motifs[key] = ms;
			}
			auto ms = key in motifs;
			foreach (c; eng.contextSubgraph)
				if (!ms.allObservedConditions.canFind(c))
					ms.allObservedConditions ~= c;

			if (eng.finalOutcome)
			{
				if (!ms.passEngrams.canFind(eng.id))
					ms.passEngrams ~= eng.id;
				if (!ms.sharedInitialized)
				{
					ms.sharedConditions = eng.contextSubgraph.dup;
					ms.sharedInitialized = true;
				}
				else
				{
					string[] intersection;
					foreach (c; ms.sharedConditions)
						if (eng.contextSubgraph.canFind(c))
							intersection ~= c;
					ms.sharedConditions = intersection;
				}
			}
			else
			{
				if (!ms.failEngrams.canFind(eng.id))
					ms.failEngrams ~= eng.id;
			}
		}
	}

	auto keys = motifs.keys;
	keys.sort();
	foreach (key; keys)
	{
		auto ms = motifs[key];
		size_t total = ms.passEngrams.length + ms.failEngrams.length;
		if (total < minSupport)
			continue;
		report.candidateMotifs++;

		// Locate existing non-macro non-exception edge between (from, to), else mint consolidated `produces` rule edge.
		string edgeId = "";
		foreach (eid; g.outgoingIds(ms.from))
		{
			auto e = g.getEdge(eid);
			if (e !is null && e.to == ms.to && !e.isMacro && isTraversableInferenceEdge(e.kind))
			{
				edgeId = eid;
				break;
			}
		}
		if (edgeId.length == 0)
		{
			SemiringWeight w;
			w.corroborations = 0;
			w.contradictions = 0;
			w.promotionThreshold = minSupport;
			w.cert.scopeTag = "consolidated_motif";
			edgeId = g.addEdge(ms.from, ms.to, EdgeKind.produces, w, "motif_" ~ ms.from ~ "_" ~ ms.to);
			report.createdRuleEdgeIds ~= edgeId;
		}

		auto edge = g.getEdgeMut(edgeId);
		if (edge is null) continue;

		// Retain all supporting and observed conditions in provenance certificate (never delete conditions).
		foreach (c; ms.sharedConditions)
			edge.weight.cert.addCondition(c);
		foreach (c; ms.allObservedConditions)
			edge.weight.cert.addCondition(c);
		foreach (eid; ms.passEngrams)
		{
			if (!edge.weight.cert.supportingEngrams.canFind(eid))
			{
				edge.weight.cert.addSupport(eid);
				edge.weight.corroborations++;
			}
		}
		foreach (eid; ms.failEngrams)
		{
			if (!edge.weight.cert.contradictingEngrams.canFind(eid))
			{
				edge.weight.cert.addContradiction(eid);
				edge.weight.contradictions++;
			}
		}

		edge.weight.cert.note = "consolidated: pass=" ~ ms.passEngrams.length.to!string
			~ " fail=" ~ ms.failEngrams.length.to!string
			~ " invariant_conds=" ~ ms.sharedConditions.length.to!string;

		auto lc = edge.weight.recomputeLifecycle();
		// Link epistemic `derived_from` edges to source engrams.
		foreach (engramId; ms.passEngrams)
		{
			string engRef = "engram:" ~ engramId;
			g.ensureNode(engRef, NodeKind.engram_ref, engramId);
			g.addEdge(edge.to, engRef, EdgeKind.derived_from);
		}

		final switch (lc)
		{
		case RuleLifecycle.verified_rule:        report.rulesPromoted++; break;
		case RuleLifecycle.maybe_rule:           report.rulesMarkedMaybe++; break;
		case RuleLifecycle.contested_hypothesis: report.rulesContested++; break;
		}
	}
	return report;
}

/// Summary of macro-edge path compression (chunking).
struct CompressionReport
{
	size_t chainsEvaluated;
	size_t macroEdgesCreated;
	string[] createdMacroIds;
}

/// Compile recurring successful multi-hop chains (`A -> B -> C -> D`) into macro shortcut edges (`A => D`),
/// while preserving all underlying primitive edges for auditing and rollback.
CompressionReport compressPaths(PropertyGraph g, const(Engram)[] engrams, uint minFreq = 3)
{
	CompressionReport report;

	struct ChainStats
	{
		string from;
		string to;
		string[] edgeIds;
		string[] engramIds;
		ProvenanceCertificate cert;
	}

	ChainStats[string] chains;

	foreach (ref eng; engrams)
	{
		if (!eng.finalOutcome || eng.pathEdgeIds.length < 2)
			continue;

		// Ensure all edges exist and are non-macro primitives.
		bool allValid = true;
		string fromNode = "";
		string toNode = "";
		string key = "";
		foreach (idx, eid; eng.pathEdgeIds)
		{
			auto e = g.getEdge(eid);
			if (e is null || e.isMacro || e.weight.lifecycle == RuleLifecycle.contested_hypothesis)
			{
				allValid = false;
				break;
			}
			if (idx == 0) fromNode = e.from;
			toNode = e.to;
			key ~= (idx > 0 ? "|" : "") ~ eid;
		}
		if (!allValid || fromNode == toNode)
			continue;

		if (key !in chains)
		{
			ChainStats cs;
			cs.from = fromNode;
			cs.to = toNode;
			cs.edgeIds = eng.pathEdgeIds.dup;
			cs.cert.scopeTag = "macro_compression";
			chains[key] = cs;
		}
		auto cs = key in chains;
		if (!cs.engramIds.canFind(eng.id))
		{
			cs.engramIds ~= eng.id;
			cs.cert.addSupport(eng.id);
			foreach (c; eng.contextSubgraph)
				cs.cert.addCondition(c);
		}
	}

	auto keys = chains.keys;
	keys.sort();
	foreach (key; keys)
	{
		auto cs = chains[key];
		report.chainsEvaluated++;
		if (cs.engramIds.length < minFreq)
			continue;

		// Avoid duplicating an already-compiled identical macro edge.
		bool existsMacro = false;
		foreach (eid; g.outgoingIds(cs.from))
		{
			auto e = g.getEdge(eid);
			if (e !is null && e.isMacro && e.to == cs.to && e.expandedEdgeIds == cs.edgeIds)
			{
				existsMacro = true;
				break;
			}
		}
		if (existsMacro)
			continue;

		SemiringWeight w;
		w.corroborations = cast(uint) cs.engramIds.length;
		w.contradictions = 0;
		w.priorStrength = 0.9;
		w.cert = cs.cert.clone();
		double chainRel = 1.0;
		string[] reqConds;
		foreach (peid; cs.edgeIds)
		{
			auto pe = g.getEdge(peid);
			if (pe is null) continue;
			chainRel = semiringExtendScore(chainRel, pe.weight.reliability());
			w.cert.mergeFrom(pe.weight.cert);
			foreach (rc; pe.requiredConditions)
				if (!reqConds.canFind(rc))
					reqConds ~= rc;
		}
		w.cert.note = "macro_hops=" ~ cs.edgeIds.length.to!string ~ " chain_rel=" ~ chainRel.to!string;
		w.recomputeLifecycle();

		string mid = g.addEdge(cs.from, cs.to, EdgeKind.macro_shortcut, w,
			"macro_" ~ cs.from ~ "_to_" ~ cs.to, reqConds, "", true);
		auto mEdge = g.getEdgeMut(mid);
		if (mEdge !is null)
		{
			mEdge.isMacro = true;
			mEdge.expandedEdgeIds = cs.edgeIds.dup;
		}
		report.macroEdgesCreated++;
		report.createdMacroIds ~= mid;
	}
	return report;
}

/// Roll back a macro shortcut edge without deleting its retained primitive edges.
bool rollbackMacroEdge(PropertyGraph g, string macroEdgeId, out string[] retainedPrimitiveEdgeIds)
{
	auto e = g.getEdge(macroEdgeId);
	if (e is null || !e.isMacro)
		return false;
	retainedPrimitiveEdgeIds = e.expandedEdgeIds.dup;
	return g.removeEdge(macroEdgeId);
}
