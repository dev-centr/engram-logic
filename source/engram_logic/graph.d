module engram_logic.graph;

import std.algorithm : canFind, sort, startsWith, endsWith;
import std.array : appender, array, split;
import std.conv : to;
import std.file : dirEntries, exists, isDir, readText, SpanMode;
import std.json;
import std.path : baseName, buildNormalizedPath, extension, relativePath;
import std.string : indexOf, strip, toLower;

/// Kind of node inside the unified property graph.
enum NodeKind
{
	module_,
	symbol,
	type_,
	fn_,
	field_,
	fixture,
	rule_node,
	/// Anonymous latent concept node (`nc` / `latent_state_N`) before any human label is attached.
	latent_concept,
	engram_ref,
	condition,
	abstract_guard
}

/// Edge kinds spanning Layer 1 code AST/dependency edges and minimal operational atoms.
enum EdgeKind
{
	// Layer 1 Code AST / dependency edges
	calls,
	imports,
	inherits_from,
	implements,
	mutates,
	depends_on,

	// Ontology atoms
	is_a,
	instance_of,
	part_of,

	// Causal & precondition atoms
	requires,
	causes,
	produces,
	inhibits,
	blocks,

	// Epistemic / provenance atoms
	observed_in,
	derived_from,

	// Compiled path-compression shortcut (`A => D`), retaining underlying edge IDs
	macro_shortcut
}

/// Rule lifecycle status driven by the provenance semiring.
enum RuleLifecycle
{
	verified_rule,
	maybe_rule,
	contested_hypothesis
}

@nogc pure nothrow @safe
bool isCodeEdge(EdgeKind k)
{
	final switch (k)
	{
	case EdgeKind.calls:
	case EdgeKind.imports:
	case EdgeKind.inherits_from:
	case EdgeKind.implements:
	case EdgeKind.mutates:
	case EdgeKind.depends_on:
		return true;
	case EdgeKind.is_a:
	case EdgeKind.instance_of:
	case EdgeKind.part_of:
	case EdgeKind.requires:
	case EdgeKind.causes:
	case EdgeKind.produces:
	case EdgeKind.inhibits:
	case EdgeKind.blocks:
	case EdgeKind.observed_in:
	case EdgeKind.derived_from:
	case EdgeKind.macro_shortcut:
		return false;
	}
}

@nogc pure nothrow @safe
bool isOntologyAtom(EdgeKind k)
{
	return k == EdgeKind.is_a || k == EdgeKind.instance_of || k == EdgeKind.part_of;
}

@nogc pure nothrow @safe
bool isCausalAtom(EdgeKind k)
{
	return k == EdgeKind.requires || k == EdgeKind.causes || k == EdgeKind.produces
		|| k == EdgeKind.inhibits || k == EdgeKind.blocks;
}

@nogc pure nothrow @safe
bool isExceptionEdge(EdgeKind k)
{
	return k == EdgeKind.inhibits || k == EdgeKind.blocks;
}

@nogc pure nothrow @safe
bool isEpistemicAtom(EdgeKind k)
{
	return k == EdgeKind.observed_in || k == EdgeKind.derived_from;
}

@nogc pure nothrow @safe
bool isTraversableInferenceEdge(EdgeKind k)
{
	return !isExceptionEdge(k) && !isEpistemicAtom(k);
}

@nogc pure nothrow @safe
string edgeKindName(EdgeKind k)
{
	final switch (k)
	{
	case EdgeKind.calls:         return "calls";
	case EdgeKind.imports:       return "imports";
	case EdgeKind.inherits_from: return "inherits_from";
	case EdgeKind.implements:    return "implements";
	case EdgeKind.mutates:       return "mutates";
	case EdgeKind.depends_on:    return "depends_on";
	case EdgeKind.is_a:          return "is_a";
	case EdgeKind.instance_of:   return "instance_of";
	case EdgeKind.part_of:       return "part_of";
	case EdgeKind.requires:      return "requires";
	case EdgeKind.causes:        return "causes";
	case EdgeKind.produces:      return "produces";
	case EdgeKind.inhibits:      return "inhibits";
	case EdgeKind.blocks:        return "blocks";
	case EdgeKind.observed_in:   return "observed_in";
	case EdgeKind.derived_from:  return "derived_from";
	case EdgeKind.macro_shortcut:return "macro_shortcut";
	}
}

@nogc pure nothrow @safe
bool parseEdgeKind(string s, out EdgeKind result)
{
	switch (s)
	{
	case "calls":          result = EdgeKind.calls; return true;
	case "imports":        result = EdgeKind.imports; return true;
	case "inherits_from":  result = EdgeKind.inherits_from; return true;
	case "implements":     result = EdgeKind.implements; return true;
	case "mutates":        result = EdgeKind.mutates; return true;
	case "depends_on":     result = EdgeKind.depends_on; return true;
	case "is_a":           result = EdgeKind.is_a; return true;
	case "instance_of":    result = EdgeKind.instance_of; return true;
	case "part_of":        result = EdgeKind.part_of; return true;
	case "requires":       result = EdgeKind.requires; return true;
	case "causes":         result = EdgeKind.causes; return true;
	case "produces":       result = EdgeKind.produces; return true;
	case "inhibits":       result = EdgeKind.inhibits; return true;
	case "blocks":         result = EdgeKind.blocks; return true;
	case "observed_in":    result = EdgeKind.observed_in; return true;
	case "derived_from":   result = EdgeKind.derived_from; return true;
	case "macro_shortcut": result = EdgeKind.macro_shortcut; return true;
	default:               return false;
	}
}

@nogc pure nothrow @safe
string nodeKindName(NodeKind k)
{
	final switch (k)
	{
	case NodeKind.module_:        return "module";
	case NodeKind.symbol:         return "symbol";
	case NodeKind.type_:          return "type";
	case NodeKind.fn_:            return "fn";
	case NodeKind.field_:         return "field";
	case NodeKind.fixture:        return "fixture";
	case NodeKind.rule_node:      return "rule_node";
	case NodeKind.latent_concept: return "latent_concept";
	case NodeKind.engram_ref:     return "engram_ref";
	case NodeKind.condition:      return "condition";
	case NodeKind.abstract_guard: return "abstract_guard";
	}
}

@nogc pure nothrow @safe
bool parseNodeKind(string s, out NodeKind result)
{
	switch (s)
	{
	case "module":         result = NodeKind.module_; return true;
	case "symbol":         result = NodeKind.symbol; return true;
	case "type":           result = NodeKind.type_; return true;
	case "fn":             result = NodeKind.fn_; return true;
	case "field":          result = NodeKind.field_; return true;
	case "fixture":        result = NodeKind.fixture; return true;
	case "rule_node":      result = NodeKind.rule_node; return true;
	case "latent_concept": result = NodeKind.latent_concept; return true;
	case "engram_ref":     result = NodeKind.engram_ref; return true;
	case "condition":      result = NodeKind.condition; return true;
	case "abstract_guard": result = NodeKind.abstract_guard; return true;
	default:               return false;
	}
}

@nogc pure nothrow @safe
string lifecycleName(RuleLifecycle lc)
{
	final switch (lc)
	{
	case RuleLifecycle.verified_rule:        return "verified_rule";
	case RuleLifecycle.maybe_rule:           return "maybe_rule";
	case RuleLifecycle.contested_hypothesis: return "contested_hypothesis";
	}
}

@nogc pure nothrow @safe
bool parseLifecycle(string s, out RuleLifecycle result)
{
	switch (s)
	{
	case "verified_rule":        result = RuleLifecycle.verified_rule; return true;
	case "maybe_rule":           result = RuleLifecycle.maybe_rule; return true;
	case "contested_hypothesis": result = RuleLifecycle.contested_hypothesis; return true;
	default:                     return false;
	}
}

/// Scoped provenance certificate retained across promotions and refactorings.
struct ProvenanceCertificate
{
	string[] validatedConditions;
	string[] supportingEngrams;
	string[] contradictingEngrams;
	string scopeTag;
	string note;

	ProvenanceCertificate clone() const
	{
		ProvenanceCertificate copy;
		copy.validatedConditions = validatedConditions.dup;
		copy.supportingEngrams = supportingEngrams.dup;
		copy.contradictingEngrams = contradictingEngrams.dup;
		copy.scopeTag = scopeTag;
		copy.note = note;
		return copy;
	}

	/// Add a condition without erasing any previously recorded condition.
	void addCondition(string cond)
	{
		if (cond.length && !validatedConditions.canFind(cond))
			validatedConditions ~= cond;
	}

	void addSupport(string engramId)
	{
		if (engramId.length && !supportingEngrams.canFind(engramId))
			supportingEngrams ~= engramId;
	}

	void addContradiction(string engramId)
	{
		if (engramId.length && !contradictingEngrams.canFind(engramId))
			contradictingEngrams ~= engramId;
	}

	/// Merge another certificate into this one without dropping evidence.
	void mergeFrom(ref const ProvenanceCertificate other)
	{
		foreach (c; other.validatedConditions)
			addCondition(c);
		foreach (e; other.supportingEngrams)
			addSupport(e);
		foreach (e; other.contradictingEngrams)
			addContradiction(e);
		if (scopeTag.length == 0 && other.scopeTag.length)
			scopeTag = other.scopeTag;
		if (other.note.length && note.indexOf(other.note) < 0)
			note = note.length ? (note ~ " | " ~ other.note) : other.note;
	}
}

/// Weighted provenance semiring annotation stored on every rule and edge.
struct SemiringWeight
{
	uint corroborations = 1;
	uint contradictions = 0;
	uint contradictionThreshold = 2;
	uint promotionThreshold = 2;
	double priorStrength = 0.85;
	RuleLifecycle lifecycle = RuleLifecycle.maybe_rule;
	ProvenanceCertificate cert;

	SemiringWeight clone() const
	{
		SemiringWeight copy;
		copy.corroborations = corroborations;
		copy.contradictions = contradictions;
		copy.contradictionThreshold = contradictionThreshold;
		copy.promotionThreshold = promotionThreshold;
		copy.priorStrength = priorStrength;
		copy.lifecycle = lifecycle;
		copy.cert = cert.clone();
		return copy;
	}

	/// Posterior reliability estimate in (0, 1] using Beta(1,1)-smoothed support.
	@nogc pure nothrow @safe
	double reliability() const
	{
		double num = (cast(double) corroborations + priorStrength);
		double den = (cast(double) corroborations + cast(double) contradictions + 1.0);
		double r = den > 0.0 ? num / den : 0.0;
		if (r < 0.01) return 0.01;
		if (r > 1.0) return 1.0;
		return r;
	}

	/// Recompute lifecycle state while never dropping provenance certificate data.
	@nogc pure nothrow @safe
	RuleLifecycle recomputeLifecycle()
	{
		if (contradictions >= contradictionThreshold)
			lifecycle = RuleLifecycle.contested_hypothesis;
		else if (corroborations >= promotionThreshold && contradictions == 0)
			lifecycle = RuleLifecycle.verified_rule;
		else
			lifecycle = RuleLifecycle.maybe_rule;
		return lifecycle;
	}

	/// Record corroborating evidence from an engram and recompute lifecycle.
	RuleLifecycle recordCorroboration(string engramId, const(string)[] conditions = null)
	{
		corroborations++;
		cert.addSupport(engramId);
		foreach (c; conditions)
			cert.addCondition(c);
		return recomputeLifecycle();
	}

	/// Record contradicting evidence; returns true when crossing into contested_hypothesis.
	bool recordContradiction(string engramId, const(string)[] conditions = null)
	{
		auto prev = lifecycle;
		contradictions++;
		cert.addContradiction(engramId);
		foreach (c; conditions)
			cert.addCondition(c);
		auto next = recomputeLifecycle();
		return next == RuleLifecycle.contested_hypothesis && prev != RuleLifecycle.contested_hypothesis;
	}
}

/// Pure semiring extend operator (⊗) along sequential proof hops.
@nogc pure nothrow @safe
double semiringExtendScore(double a, double b)
{
	return a * b;
}

/// Pure semiring combine operator (⊕) across parallel/degenerate proof paths (max-plus noisy-OR capped).
@nogc pure nothrow @safe
double semiringCombineScore(double a, double b)
{
	double noisyOr = 1.0 - (1.0 - a) * (1.0 - b);
	return noisyOr > 1.0 ? 1.0 : noisyOr;
}

/// Node in the unified property graph.
struct GraphNode
{
	string id;
	NodeKind kind;
	/// Optional human-readable label; anonymous latent concepts start with empty label.
	string label;
	string file;
	size_t line;
	bool isAnonymous;
	string[string] attrs;

	GraphNode clone() const
	{
		GraphNode copy;
		copy.id = id;
		copy.kind = kind;
		copy.label = label;
		copy.file = file;
		copy.line = line;
		copy.isAnonymous = isAnonymous;
		foreach (k, v; attrs)
			copy.attrs[k] = v;
		return copy;
	}
}

/// Directed typed edge in the unified property graph.
struct GraphEdge
{
	string id;
	string from;
	string to;
	EdgeKind kind;
	SemiringWeight weight;
	/// True when this edge is a compiled macro shortcut (`A => D`).
	bool isMacro;
	/// Primitive edge IDs retained for auditability and rollback of macro shortcuts.
	string[] expandedEdgeIds;
	/// Preconditions required to activate this edge (e.g. `env=windows` or `latent_state_1`).
	string[] requiredConditions;
	/// Optional named rule label (can be targeted by `inhibits`/`blocks`).
	string ruleLabel;
	long createdAtSeq;

	GraphEdge clone() const
	{
		GraphEdge copy;
		copy.id = id;
		copy.from = from;
		copy.to = to;
		copy.kind = kind;
		copy.weight = weight.clone();
		copy.isMacro = isMacro;
		copy.expandedEdgeIds = expandedEdgeIds.dup;
		copy.requiredConditions = requiredConditions.dup;
		copy.ruleLabel = ruleLabel;
		copy.createdAtSeq = createdAtSeq;
		return copy;
	}
}

/// Unified typed property graph holding AST edges, ontology/causal/epistemic atoms, and rules.
class PropertyGraph
{
	GraphNode[string] nodes;
	GraphEdge[string] edges;
	string[][string] outAdj;
	string[][string] inAdj;
	string[] nodeOrder;
	string[] edgeOrder;
	private size_t nextEdgeSeq = 1;
	private size_t nextLatentSeq = 1;
	private size_t nextGuardSeq = 1;

	PropertyGraph clone() const
	{
		auto g = new PropertyGraph();
		g.nextEdgeSeq = nextEdgeSeq;
		g.nextLatentSeq = nextLatentSeq;
		g.nextGuardSeq = nextGuardSeq;
		foreach (id; nodeOrder)
		{
			auto p = id in nodes;
			if (p !is null)
			{
				g.nodes[id] = p.clone();
				g.nodeOrder ~= id;
			}
		}
		foreach (id; edgeOrder)
		{
			auto p = id in edges;
			if (p !is null)
			{
				auto c = p.clone();
				g.edges[id] = c;
				g.edgeOrder ~= id;
				g.outAdj[c.from] ~= id;
				g.inAdj[c.to] ~= id;
			}
		}
		return g;
	}

	bool hasNode(string id) const
	{
		return (id in nodes) !is null;
	}

	const(GraphNode)* getNode(string id) const
	{
		return id in nodes;
	}

	GraphNode* getNodeMut(string id)
	{
		return id in nodes;
	}

	const(GraphEdge)* getEdge(string id) const
	{
		return id in edges;
	}

	GraphEdge* getEdgeMut(string id)
	{
		return id in edges;
	}

	/// Add or update a node while preserving insertion order.
	string addNode(GraphNode n)
	{
		if (n.id !in nodes)
			nodeOrder ~= n.id;
		nodes[n.id] = n;
		return n.id;
	}

	string ensureNode(string id, NodeKind kind, string label = "", string file = "", size_t line = 0)
	{
		if (auto existing = id in nodes)
		{
			if (existing.label.length == 0 && label.length > 0 && !existing.isAnonymous)
				existing.label = label;
			if (existing.file.length == 0 && file.length > 0)
				existing.file = file;
			if (existing.line == 0 && line > 0)
				existing.line = line;
			return id;
		}
		GraphNode n;
		n.id = id;
		n.kind = kind;
		n.label = label;
		n.file = file;
		n.line = line;
		n.isAnonymous = (kind == NodeKind.latent_concept && label.length == 0);
		return addNode(n);
	}

	/// Mint a first-class anonymous latent concept node (`latent_state_N`) before any label exists.
	string addAnonymousConcept(string[string] attrs = null, string scopeNote = "")
	{
		string id;
		do
		{
			id = "latent_state_" ~ nextLatentSeq.to!string;
			nextLatentSeq++;
		}
		while (id in nodes);

		GraphNode n;
		n.id = id;
		n.kind = NodeKind.latent_concept;
		n.label = ""; // Explicitly unnamed prior to human/cross-modal grounding.
		n.isAnonymous = true;
		foreach (k, v; attrs)
			n.attrs[k] = v;
		if (scopeNote.length)
			n.attrs["origin_note"] = scopeNote;
		return addNode(n);
	}

	/// Mint an intermediate abstract guard node used by wake-sleep refactoring.
	string addAbstractGuard(string note = "")
	{
		string id;
		do
		{
			id = "abstract_guard_" ~ nextGuardSeq.to!string;
			nextGuardSeq++;
		}
		while (id in nodes);

		GraphNode n;
		n.id = id;
		n.kind = NodeKind.abstract_guard;
		n.label = id;
		n.isAnonymous = false;
		if (note.length)
			n.attrs["note"] = note;
		return addNode(n);
	}

	/// Attach a human-readable label to a previously anonymous latent node once grounded.
	bool attachLabel(string nodeId, string label)
	{
		if (auto n = nodeId in nodes)
		{
			n.label = label;
			n.isAnonymous = false;
			return true;
		}
		return false;
	}

	/// Add an edge (or return existing matching non-macro edge id when deduplicating identical edges).
	string addEdge(string from, string to, EdgeKind kind,
		SemiringWeight weight = SemiringWeight.init,
		string ruleLabel = "",
		const(string)[] requiredConditions = null,
		string explicitId = "",
		bool allowDuplicate = false)
	{
		ensureNode(from, inferKindFromId(from));
		ensureNode(to, inferKindFromId(to));

		if (!allowDuplicate && explicitId.length == 0)
		{
			if (auto outs = from in outAdj)
			{
				foreach (eid; *outs)
				{
					auto e = eid in edges;
					if (e !is null && e.to == to && e.kind == kind && !e.isMacro
						&& e.ruleLabel == ruleLabel && e.requiredConditions == requiredConditions)
					{
						return eid;
					}
				}
			}
		}

		string id = explicitId;
		if (id.length == 0)
		{
			do
			{
				id = "e" ~ nextEdgeSeq.to!string;
				nextEdgeSeq++;
			}
			while (id in edges);
		}
		else if (id in edges)
		{
			return id;
		}

		GraphEdge e;
		e.id = id;
		e.from = from;
		e.to = to;
		e.kind = kind;
		e.weight = weight.clone();
		e.ruleLabel = ruleLabel;
		e.requiredConditions = requiredConditions.dup;
		e.createdAtSeq = cast(long) nextEdgeSeq;
		edges[id] = e;
		edgeOrder ~= id;
		outAdj[from] ~= id;
		inAdj[to] ~= id;
		return id;
	}

	/// Remove an edge from maps and adjacency lists (used mainly for macro rollback or dedup during sleep refactor).
	bool removeEdge(string edgeId)
	{
		auto p = edgeId in edges;
		if (p is null)
			return false;
		string from = p.from;
		string to = p.to;
		edges.remove(edgeId);
		edgeOrder = removeString(edgeOrder, edgeId);
		if (auto outs = from in outAdj)
			*outs = removeString(*outs, edgeId);
		if (auto ins = to in inAdj)
			*ins = removeString(*ins, edgeId);
		return true;
	}

	const(string)[] outgoingIds(string nodeId) const
	{
		if (auto p = nodeId in outAdj)
			return *p;
		return [];
	}

	const(string)[] incomingIds(string nodeId) const
	{
		if (auto p = nodeId in inAdj)
			return *p;
		return [];
	}

	/// Return all `inhibits`/`blocks` edges targeting an edge ID, rule label, or node ID.
	string[] inhibitorsFor(string targetId) const
	{
		string[] result;
		if (auto ins = targetId in inAdj)
		{
			foreach (eid; *ins)
			{
				if (auto e = eid in edges)
				{
					if (isExceptionEdge(e.kind))
						result ~= eid;
				}
			}
		}
		return result;
	}

	/// Resolve a node ID by exact id or matching label (case-sensitive first, then insensitive).
	string resolveNode(string query) const
	{
		if (query in nodes)
			return query;
		foreach (id; nodeOrder)
		{
			auto n = id in nodes;
			if (n !is null && n.label == query)
				return id;
		}
		auto ql = query.toLower();
		foreach (id; nodeOrder)
		{
			auto n = id in nodes;
			if (n !is null && (id.toLower() == ql || n.label.toLower() == ql || id.toLower().endsWith(":" ~ ql)))
				return id;
		}
		return "";
	}

	/// Count total `inhibits`/`blocks` edges in the graph.
	size_t countExceptionEdges() const
	{
		size_t count = 0;
		foreach (id; edgeOrder)
			if (auto e = id in edges)
				if (isExceptionEdge(e.kind))
					count++;
		return count;
	}

	/// Count anonymous latent concept nodes (`latent_state_N`).
	size_t countAnonymousConcepts() const
	{
		size_t count = 0;
		foreach (id; nodeOrder)
			if (auto n = id in nodes)
				if (n.kind == NodeKind.latent_concept && n.isAnonymous)
					count++;
		return count;
	}

	/// Count compiled macro shortcut edges (`A => D`).
	size_t countMacroEdges() const
	{
		size_t count = 0;
		foreach (id; edgeOrder)
			if (auto e = id in edges)
				if (e.isMacro)
					count++;
		return count;
	}

	/// Serialize graph deterministically to JSON.
	JSONValue toJson() const
	{
		JSONValue root = JSONValue.emptyObject;
		root["schema"] = "engram-logic.graph.v1";
		root["nextEdgeSeq"] = cast(long) nextEdgeSeq;
		root["nextLatentSeq"] = cast(long) nextLatentSeq;
		root["nextGuardSeq"] = cast(long) nextGuardSeq;

		JSONValue[] nodeArr;
		foreach (id; nodeOrder)
		{
			auto n = id in nodes;
			if (n is null) continue;
			JSONValue jn = JSONValue.emptyObject;
			jn["id"] = n.id;
			jn["kind"] = nodeKindName(n.kind);
			jn["label"] = n.label;
			jn["file"] = n.file;
			jn["line"] = cast(long) n.line;
			jn["isAnonymous"] = n.isAnonymous;
			JSONValue attrs = JSONValue.emptyObject;
			auto keys = n.attrs.keys;
			keys.sort();
			foreach (k; keys)
				attrs[k] = n.attrs[k];
			jn["attrs"] = attrs;
			nodeArr ~= jn;
		}
		root["nodes"] = JSONValue(nodeArr);

		JSONValue[] edgeArr;
		foreach (id; edgeOrder)
		{
			auto e = id in edges;
			if (e is null) continue;
			JSONValue je = JSONValue.emptyObject;
			je["id"] = e.id;
			je["from"] = e.from;
			je["to"] = e.to;
			je["kind"] = edgeKindName(e.kind);
			je["isMacro"] = e.isMacro;
			je["expandedEdgeIds"] = stringArrayToJson(e.expandedEdgeIds);
			je["requiredConditions"] = stringArrayToJson(e.requiredConditions);
			je["ruleLabel"] = e.ruleLabel;
			je["createdAtSeq"] = e.createdAtSeq;

			JSONValue jw = JSONValue.emptyObject;
			jw["corroborations"] = cast(long) e.weight.corroborations;
			jw["contradictions"] = cast(long) e.weight.contradictions;
			jw["contradictionThreshold"] = cast(long) e.weight.contradictionThreshold;
			jw["promotionThreshold"] = cast(long) e.weight.promotionThreshold;
			jw["priorStrength"] = e.weight.priorStrength;
			jw["lifecycle"] = lifecycleName(e.weight.lifecycle);
			JSONValue jc = JSONValue.emptyObject;
			jc["validatedConditions"] = stringArrayToJson(e.weight.cert.validatedConditions);
			jc["supportingEngrams"] = stringArrayToJson(e.weight.cert.supportingEngrams);
			jc["contradictingEngrams"] = stringArrayToJson(e.weight.cert.contradictingEngrams);
			jc["scopeTag"] = e.weight.cert.scopeTag;
			jc["note"] = e.weight.cert.note;
			jw["cert"] = jc;
			je["weight"] = jw;
			edgeArr ~= je;
		}
		root["edges"] = JSONValue(edgeArr);
		return root;
	}

	string serializeJson(bool pretty = true) const
	{
		auto jv = toJson();
		return pretty ? jv.toPrettyString() : jv.toString();
	}

	static PropertyGraph fromJson(const JSONValue root)
	{
		if (root.type != JSONType.object)
			throw new Exception("Graph JSON root must be an object.");

		auto g = new PropertyGraph();
		if (auto p = "nextEdgeSeq" in root) g.nextEdgeSeq = cast(size_t) getLong(*p, 1);
		if (auto p = "nextLatentSeq" in root) g.nextLatentSeq = cast(size_t) getLong(*p, 1);
		if (auto p = "nextGuardSeq" in root) g.nextGuardSeq = cast(size_t) getLong(*p, 1);

		if (auto jnodes = "nodes" in root)
		{
			if (jnodes.type != JSONType.array)
				throw new Exception("Graph JSON 'nodes' must be an array.");
			foreach (jn; jnodes.array)
			{
				GraphNode n;
				n.id = getStr(jn, "id");
				NodeKind nk = NodeKind.symbol;
				if (parseNodeKind(getStr(jn, "kind", "symbol"), nk))
					n.kind = nk;
				n.label = getStr(jn, "label");
				n.file = getStr(jn, "file");
				n.line = cast(size_t) getLongField(jn, "line", 0);
				n.isAnonymous = getBool(jn, "isAnonymous", false);
				if (auto ja = "attrs" in jn)
				{
					if (ja.type == JSONType.object)
						foreach (k, v; ja.object)
							n.attrs[k] = v.type == JSONType.string ? v.str : v.toString();
				}
				g.addNode(n);
			}
		}

		if (auto jedges = "edges" in root)
		{
			if (jedges.type != JSONType.array)
				throw new Exception("Graph JSON 'edges' must be an array.");
			foreach (je; jedges.array)
			{
				GraphEdge e;
				e.id = getStr(je, "id");
				e.from = getStr(je, "from");
				e.to = getStr(je, "to");
				EdgeKind ek = EdgeKind.depends_on;
				if (!parseEdgeKind(getStr(je, "kind", "depends_on"), ek))
					throw new Exception("Unknown edge kind: " ~ getStr(je, "kind"));
				e.kind = ek;
				e.isMacro = getBool(je, "isMacro", false);
				e.expandedEdgeIds = getStrArray(je, "expandedEdgeIds");
				e.requiredConditions = getStrArray(je, "requiredConditions");
				e.ruleLabel = getStr(je, "ruleLabel");
				e.createdAtSeq = getLongField(je, "createdAtSeq", 0);

				if (auto jw = "weight" in je)
				{
					if (jw.type == JSONType.object)
					{
						e.weight.corroborations = cast(uint) getLongField(*jw, "corroborations", 1);
						e.weight.contradictions = cast(uint) getLongField(*jw, "contradictions", 0);
						e.weight.contradictionThreshold = cast(uint) getLongField(*jw, "contradictionThreshold", 2);
						e.weight.promotionThreshold = cast(uint) getLongField(*jw, "promotionThreshold", 2);
						e.weight.priorStrength = getDoubleField(*jw, "priorStrength", 0.85);
						RuleLifecycle lc = RuleLifecycle.maybe_rule;
						if (parseLifecycle(getStr(*jw, "lifecycle", "maybe_rule"), lc))
							e.weight.lifecycle = lc;
						if (auto jc = "cert" in *jw)
						{
							if (jc.type == JSONType.object)
							{
								e.weight.cert.validatedConditions = getStrArray(*jc, "validatedConditions");
								e.weight.cert.supportingEngrams = getStrArray(*jc, "supportingEngrams");
								e.weight.cert.contradictingEngrams = getStrArray(*jc, "contradictingEngrams");
								e.weight.cert.scopeTag = getStr(*jc, "scopeTag");
								e.weight.cert.note = getStr(*jc, "note");
							}
						}
					}
				}
				g.ensureNode(e.from, inferKindFromId(e.from));
				g.ensureNode(e.to, inferKindFromId(e.to));
				g.edges[e.id] = e;
				g.edgeOrder ~= e.id;
				g.outAdj[e.from] ~= e.id;
				g.inAdj[e.to] ~= e.id;
			}
		}

		return g;
	}

	static PropertyGraph loadFromFile(string path)
	{
		auto raw = readText(path);
		auto parsed = parseJSON(raw);
		return fromJson(parsed);
	}
}

private string[] removeString(string[] arr, string target)
{
	auto app = appender!(string[])();
	foreach (s; arr)
		if (s != target)
			app.put(s);
	return app.data;
}

@nogc pure nothrow @safe
private NodeKind inferKindFromId(string id)
{
	if (id.startsWith("mod:")) return NodeKind.module_;
	if (id.startsWith("fn:")) return NodeKind.fn_;
	if (id.startsWith("type:")) return NodeKind.type_;
	if (id.startsWith("field:")) return NodeKind.field_;
	if (id.startsWith("fixture:")) return NodeKind.fixture;
	if (id.startsWith("latent_state_")) return NodeKind.latent_concept;
	if (id.startsWith("abstract_guard_")) return NodeKind.abstract_guard;
	if (id.startsWith("cond:")) return NodeKind.condition;
	if (id.startsWith("engram:")) return NodeKind.engram_ref;
	return NodeKind.symbol;
}

JSONValue stringArrayToJson(const(string)[] items)
{
	JSONValue[] arr;
	foreach (s; items)
		arr ~= JSONValue(s);
	return JSONValue(arr);
}

private long getLong(const JSONValue v, long fallback)
{
	if (v.type == JSONType.integer) return v.integer;
	if (v.type == JSONType.uinteger) return cast(long) v.uinteger;
	if (v.type == JSONType.float_) return cast(long) v.floating;
	return fallback;
}

string getStr(const ref JSONValue obj, string key, string fallback = "")
{
	if (obj.type != JSONType.object) return fallback;
	if (auto p = key in obj)
		if (p.type == JSONType.string)
			return p.str;
	return fallback;
}

long getLongField(const ref JSONValue obj, string key, long fallback = 0)
{
	if (obj.type != JSONType.object) return fallback;
	if (auto p = key in obj)
		return getLong(*p, fallback);
	return fallback;
}

double getDoubleField(const ref JSONValue obj, string key, double fallback = 0.0)
{
	if (obj.type != JSONType.object) return fallback;
	if (auto p = key in obj)
	{
		if (p.type == JSONType.float_) return p.floating;
		if (p.type == JSONType.integer) return cast(double) p.integer;
		if (p.type == JSONType.uinteger) return cast(double) p.uinteger;
	}
	return fallback;
}

bool getBool(const ref JSONValue obj, string key, bool fallback = false)
{
	if (obj.type != JSONType.object) return fallback;
	if (auto p = key in obj)
	{
		if (p.type == JSONType.true_) return true;
		if (p.type == JSONType.false_) return false;
	}
	return fallback;
}

string[] getStrArray(const ref JSONValue obj, string key)
{
	string[] outArr;
	if (obj.type != JSONType.object) return outArr;
	if (auto p = key in obj)
	{
		if (p.type == JSONType.array)
			foreach (item; p.array)
				if (item.type == JSONType.string)
					outArr ~= item.str;
	}
	return outArr;
}

// ============================================================================
// Lightweight Real Source Indexer (D, TypeScript/JavaScript, JSON fixtures)
// ============================================================================

struct IndexStats
{
	size_t filesScanned;
	size_t dFiles;
	size_t tsJsFiles;
	size_t jsonFiles;
	size_t nodesAdded;
	size_t edgesAdded;
}

/// Index a directory of D, TypeScript/JavaScript, and JSON files into a PropertyGraph.
PropertyGraph indexDirectory(string dirPath, out IndexStats stats)
{
	if (!exists(dirPath) || !isDir(dirPath))
		throw new Exception("Directory does not exist: " ~ dirPath);

	auto g = new PropertyGraph();
	auto rootNorm = buildNormalizedPath(dirPath);

	string[] files;
	foreach (entry; dirEntries(rootNorm, SpanMode.depth))
	{
		if (!entry.isFile)
			continue;
		auto rel = relativePath(entry.name, rootNorm);
		if (isIgnoredPath(rel))
			continue;
		auto ext = extension(entry.name).toLower();
		if (ext == ".d" || ext == ".ts" || ext == ".tsx" || ext == ".js" || ext == ".jsx" || ext == ".mjs" || ext == ".json")
			files ~= entry.name;
	}
	files.sort();

	foreach (fpath; files)
	{
		auto rel = relativePath(fpath, rootNorm).replace('\\', '/');
		auto ext = extension(fpath).toLower();
		string content;
		try
		{
			content = readText(fpath);
		}
		catch (Exception)
		{
			continue;
		}
		stats.filesScanned++;
		if (ext == ".d")
		{
			stats.dFiles++;
			indexDSource(g, rel, content);
		}
		else if (ext == ".json")
		{
			stats.jsonFiles++;
			indexJsonFixture(g, rel, content);
		}
		else
		{
			stats.tsJsFiles++;
			indexTsJsSource(g, rel, content);
		}
	}

	stats.nodesAdded = g.nodeOrder.length;
	stats.edgesAdded = g.edgeOrder.length;
	return g;
}

private string replace(string s, char from, char to)
{
	auto app = appender!string();
	foreach (c; s)
		app.put(c == from ? to : c);
	return app.data;
}

@nogc pure nothrow @safe
private bool isIgnoredPath(string rel)
{
	return rel.canFind(".git") || rel.canFind("node_modules") || rel.canFind(".dub")
		|| rel.canFind("\\bin\\") || rel.canFind("/bin/") || rel.canFind("\\dist\\") || rel.canFind("/dist/");
}

/// Strip comments and replace string literal interiors with spaces while keeping newlines intact.
private string stripCommentsAndStrings(string src, bool allowBacktick = true)
{
	auto app = appender!string();
	size_t i = 0;
	while (i < src.length)
	{
		char c = src[i];
		char next = (i + 1 < src.length) ? src[i + 1] : '\0';

		if (c == '/' && next == '/')
		{
			while (i < src.length && src[i] != '\n')
				i++;
			continue;
		}
		if (c == '/' && next == '*')
		{
			i += 2;
			while (i + 1 < src.length && !(src[i] == '*' && src[i + 1] == '/'))
			{
				if (src[i] == '\n') app.put('\n');
				i++;
			}
			i += (i + 1 < src.length) ? 2 : 0;
			continue;
		}
		if (c == '"' || c == '\'' || (allowBacktick && c == '`'))
		{
			char quote = c;
			app.put(' ');
			i++;
			while (i < src.length && src[i] != quote)
			{
				if (src[i] == '\\' && i + 1 < src.length)
				{
					i += 2;
					continue;
				}
				if (src[i] == '\n') app.put('\n');
				i++;
			}
			if (i < src.length) i++;
			app.put(' ');
			continue;
		}
		app.put(c);
		i++;
	}
	return app.data;
}

@nogc pure nothrow @safe
private bool isIdentStart(char c)
{
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_';
}

@nogc pure nothrow @safe
private bool isIdentChar(char c)
{
	return isIdentStart(c) || (c >= '0' && c <= '9');
}

@nogc pure nothrow @safe
private bool isKeyword(string s)
{
	switch (s)
	{
	case "if": case "else": case "for": case "foreach": case "while": case "do":
	case "switch": case "case": case "default": case "return": case "break":
	case "continue": case "try": case "catch": case "finally": case "throw":
	case "new": case "delete": case "sizeof": case "typeof": case "assert":
	case "cast": case "import": case "module": case "class": case "struct":
	case "interface": case "enum": case "function": case "const": case "let":
	case "var": case "auto": case "void": case "bool": case "int": case "uint":
	case "long": case "ulong": case "double": case "float": case "string":
	case "bool_": case "true": case "false": case "null": case "undefined":
	case "this": case "super": case "export": case "async": case "await":
	case "public": case "private": case "protected": case "static": case "final":
	case "override": case "extends": case "implements": case "from": case "require":
	case "mixin": case "scope": case "alias": case "template": case "unittest":
	case "in": case "out": case "ref": case "immutable": case "shared": case "pure":
	case "nothrow": case "with": case "is": case "as": case "type": case "of":
		return true;
	default:
		return false;
	}
}

private string extractQuoted(string line, size_t start = 0)
{
	for (size_t i = start; i < line.length; i++)
	{
		if (line[i] == '"' || line[i] == '\'')
		{
			char q = line[i];
			size_t j = i + 1;
			while (j < line.length && line[j] != q) j++;
			if (j < line.length) return line[i + 1 .. j];
		}
	}
	return "";
}

private void indexDSource(PropertyGraph g, string relPath, string raw)
{
	string modName = relPath;
	if (modName.endsWith(".d")) modName = modName[0 .. $ - 2];
	modName = modName.replace('/', '.');

	auto cleanLines = stripCommentsAndStrings(raw, true).split('\n');
	auto rawLines = raw.split('\n');

	// Find explicit `module foo.bar;`
	foreach (line; cleanLines)
	{
		auto t = line.strip();
		if (t.startsWith("module "))
		{
			auto semi = t.indexOf(';');
			if (semi > 7)
			{
				modName = t[7 .. semi].strip();
				break;
			}
		}
	}

	string modId = "mod:" ~ modName;
	g.ensureNode(modId, NodeKind.module_, modName, relPath, 1);

	string currentFn = modId;
	int braceDepth = 0;
	int fnBraceDepth = -1;

	foreach (idx, rawClean; cleanLines)
	{
		size_t lineNo = idx + 1;
		auto line = rawClean.strip();
		auto rawLine = idx < rawLines.length ? rawLines[idx].strip() : "";

		if (rawLine.startsWith("import "))
		{
			auto rest = rawLine[7 .. $];
			auto semi = rest.indexOf(';');
			if (semi >= 0) rest = rest[0 .. semi];
			auto colon = rest.indexOf(':');
			if (colon >= 0) rest = rest[0 .. colon];
			foreach (part; rest.split(','))
			{
				auto imp = part.strip();
				if (imp.indexOf('=') >= 0)
					imp = imp.split('=')[1].strip();
				if (imp.length)
				{
					string impId = "mod:" ~ imp;
					g.ensureNode(impId, NodeKind.module_, imp);
					g.addEdge(modId, impId, EdgeKind.imports);
					g.addEdge(modId, impId, EdgeKind.depends_on);
				}
			}
		}

		// class / interface / struct declarations
		if (line.startsWith("class ") || line.startsWith("interface ") || line.startsWith("struct ")
			|| line.startsWith("final class ") || line.startsWith("abstract class "))
		{
			auto toks = tokenizeWords(line);
			size_t kwIdx = 0;
			while (kwIdx < toks.length && toks[kwIdx] != "class" && toks[kwIdx] != "interface" && toks[kwIdx] != "struct")
				kwIdx++;
			if (kwIdx + 1 < toks.length)
			{
				string tName = toks[kwIdx + 1];
				string tId = "type:" ~ tName;
				g.ensureNode(tId, NodeKind.type_, tName, relPath, lineNo);
				g.addEdge(tId, modId, EdgeKind.part_of);

				auto col = line.indexOf(':');
				if (col > 0)
				{
					auto bases = line[col + 1 .. $];
					auto brace = bases.indexOf('{');
					if (brace >= 0) bases = bases[0 .. brace];
					foreach (b; bases.split(','))
					{
						auto baseToks = tokenizeWords(b);
						if (baseToks.length)
						{
							string bName = baseToks[0];
							string bId = "type:" ~ bName;
							g.ensureNode(bId, NodeKind.type_, bName);
							if (bName.length >= 2 && bName[0] == 'I' && bName[1] >= 'A' && bName[1] <= 'Z')
								g.addEdge(tId, bId, EdgeKind.implements);
							else
							{
								g.addEdge(tId, bId, EdgeKind.inherits_from);
								g.addEdge(tId, bId, EdgeKind.is_a);
							}
						}
					}
				}
			}
		}

		// Function definition heuristic: `... ident(...)` without leading control keyword or `;`
		if (auto fnName = detectFunctionDef(line))
		{
			if (fnName.length && !isKeyword(fnName))
			{
				currentFn = "fn:" ~ fnName;
				g.ensureNode(currentFn, NodeKind.fn_, fnName, relPath, lineNo);
				g.addEdge(currentFn, modId, EdgeKind.part_of);
				fnBraceDepth = braceDepth + (line.canFind("{") ? 0 : 1);
			}
		}

		// Extract calls and mutations inside line
		if (currentFn != modId || line.canFind("(") || line.canFind("="))
		{
			foreach (callee; extractCalls(line))
			{
				string fnSelf = currentFn.startsWith("fn:") ? currentFn[3 .. $] : "";
				if (callee != fnSelf && !isKeyword(callee))
				{
					string cId = "fn:" ~ callee;
					g.ensureNode(cId, NodeKind.fn_, callee);
					g.addEdge(currentFn, cId, EdgeKind.calls);
				}
			}
			foreach (mutTarget; extractMutations(line))
			{
				if (!isKeyword(mutTarget))
				{
					string fId = "field:" ~ mutTarget;
					g.ensureNode(fId, NodeKind.field_, mutTarget);
					g.addEdge(currentFn, fId, EdgeKind.mutates);
				}
			}
		}

		foreach (ch; line)
		{
			if (ch == '{') braceDepth++;
			else if (ch == '}')
			{
				braceDepth--;
				if (fnBraceDepth >= 0 && braceDepth <= fnBraceDepth)
				{
					currentFn = modId;
					fnBraceDepth = -1;
				}
			}
		}
	}
}

private void indexTsJsSource(PropertyGraph g, string relPath, string raw)
{
	string modName = relPath;
	foreach (ext; [".tsx", ".ts", ".jsx", ".js", ".mjs"])
		if (modName.endsWith(ext))
			modName = modName[0 .. $ - ext.length];

	string modId = "mod:" ~ modName;
	g.ensureNode(modId, NodeKind.module_, modName, relPath, 1);

	auto cleanLines = stripCommentsAndStrings(raw, true).split('\n');
	auto rawLines = raw.split('\n');

	string currentFn = modId;
	int braceDepth = 0;
	int fnBraceDepth = -1;

	foreach (idx, rawClean; cleanLines)
	{
		size_t lineNo = idx + 1;
		auto line = rawClean.strip();
		auto rawLine = idx < rawLines.length ? rawLines[idx].strip() : "";

		if (rawLine.startsWith("import ") && rawLine.canFind("from"))
		{
			auto q = extractQuoted(rawLine, rawLine.indexOf("from"));
			if (q.length)
			{
				string impId = "mod:" ~ q;
				g.ensureNode(impId, NodeKind.module_, q);
				g.addEdge(modId, impId, EdgeKind.imports);
				g.addEdge(modId, impId, EdgeKind.depends_on);
			}
		}
		else if (rawLine.canFind("require("))
		{
			auto q = extractQuoted(rawLine, rawLine.indexOf("require("));
			if (q.length)
			{
				string impId = "mod:" ~ q;
				g.ensureNode(impId, NodeKind.module_, q);
				g.addEdge(modId, impId, EdgeKind.imports);
				g.addEdge(modId, impId, EdgeKind.depends_on);
			}
		}

		// class Foo extends Bar implements Baz
		if (line.canFind("class "))
		{
			auto toks = tokenizeWords(line);
			for (size_t i = 0; i + 1 < toks.length; i++)
			{
				if (toks[i] == "class")
				{
					string tId = "type:" ~ toks[i + 1];
					g.ensureNode(tId, NodeKind.type_, toks[i + 1], relPath, lineNo);
					g.addEdge(tId, modId, EdgeKind.part_of);
					for (size_t j = i + 2; j + 1 < toks.length; j++)
					{
						if (toks[j] == "extends")
						{
							string bId = "type:" ~ toks[j + 1];
							g.ensureNode(bId, NodeKind.type_, toks[j + 1]);
							g.addEdge(tId, bId, EdgeKind.inherits_from);
							g.addEdge(tId, bId, EdgeKind.is_a);
						}
						else if (toks[j] == "implements")
						{
							string bId = "type:" ~ toks[j + 1];
							g.ensureNode(bId, NodeKind.type_, toks[j + 1]);
							g.addEdge(tId, bId, EdgeKind.implements);
						}
					}
					break;
				}
			}
		}

		// function foo(...) or const foo = (...) =>
		string fnName = "";
		if (line.canFind("function "))
		{
			auto toks = tokenizeWords(line);
			for (size_t i = 0; i + 1 < toks.length; i++)
				if (toks[i] == "function" && !isKeyword(toks[i + 1]))
				{
					fnName = toks[i + 1];
					break;
				}
		}
		else if ((line.startsWith("const ") || line.startsWith("export const ") || line.startsWith("let "))
			&& line.canFind("=>"))
		{
			auto toks = tokenizeWords(line);
			for (size_t i = 0; i + 1 < toks.length; i++)
				if ((toks[i] == "const" || toks[i] == "let") && !isKeyword(toks[i + 1]))
				{
					fnName = toks[i + 1];
					break;
				}
		}

		if (fnName.length)
		{
			currentFn = "fn:" ~ fnName;
			g.ensureNode(currentFn, NodeKind.fn_, fnName, relPath, lineNo);
			g.addEdge(currentFn, modId, EdgeKind.part_of);
			fnBraceDepth = braceDepth + (line.canFind("{") ? 0 : 1);
		}

		foreach (callee; extractCalls(line))
		{
			string fnSelf = currentFn.startsWith("fn:") ? currentFn[3 .. $] : "";
			if (callee != fnSelf && !isKeyword(callee))
			{
				string cId = "fn:" ~ callee;
				g.ensureNode(cId, NodeKind.fn_, callee);
				g.addEdge(currentFn, cId, EdgeKind.calls);
			}
		}
		foreach (mutTarget; extractMutations(line))
		{
			if (!isKeyword(mutTarget))
			{
				string fId = "field:" ~ mutTarget;
				g.ensureNode(fId, NodeKind.field_, mutTarget);
				g.addEdge(currentFn, fId, EdgeKind.mutates);
			}
		}

		foreach (ch; line)
		{
			if (ch == '{') braceDepth++;
			else if (ch == '}')
			{
				braceDepth--;
				if (fnBraceDepth >= 0 && braceDepth <= fnBraceDepth)
				{
					currentFn = modId;
					fnBraceDepth = -1;
				}
			}
		}
	}
}

private void indexJsonFixture(PropertyGraph g, string relPath, string raw)
{
	string fixId = "fixture:" ~ relPath;
	g.ensureNode(fixId, NodeKind.fixture, baseName(relPath), relPath, 1);

	JSONValue doc;
	try
	{
		doc = parseJSON(raw);
	}
	catch (Exception)
	{
		return;
	}
	if (doc.type != JSONType.object)
		return;

	auto mapRelation = (string key, EdgeKind kind) {
		if (auto p = key in doc)
		{
			if (p.type == JSONType.array)
			{
				foreach (item; p.array)
					if (item.type == JSONType.string && item.str.length)
					{
						g.ensureNode(item.str, inferKindFromId(item.str));
						g.addEdge(fixId, item.str, kind);
					}
			}
			else if (p.type == JSONType.string && p.str.length)
			{
				g.ensureNode(p.str, inferKindFromId(p.str));
				g.addEdge(fixId, p.str, kind);
			}
		}
	};

	mapRelation("depends_on", EdgeKind.depends_on);
	mapRelation("requires", EdgeKind.requires);
	mapRelation("causes", EdgeKind.causes);
	mapRelation("produces", EdgeKind.produces);
	mapRelation("inhibits", EdgeKind.inhibits);
	mapRelation("blocks", EdgeKind.blocks);
	mapRelation("observed_in", EdgeKind.observed_in);

	if (auto rules = "rules" in doc)
	{
		if (rules.type == JSONType.array)
		{
			foreach (r; rules.array)
			{
				if (r.type != JSONType.object) continue;
				string from = getStr(r, "from");
				string to = getStr(r, "to");
				EdgeKind ek = EdgeKind.requires;
				if (!from.length || !to.length || !parseEdgeKind(getStr(r, "kind", "requires"), ek))
					continue;
				SemiringWeight w;
				w.lifecycle = RuleLifecycle.maybe_rule;
				w.cert.addSupport(fixId);
				g.addEdge(from, to, ek, w, getStr(r, "label"), getStrArray(r, "conditions"));
			}
		}
	}

	// Standard package.json dependencies support
	if (auto deps = "dependencies" in doc)
	{
		if (deps.type == JSONType.object)
			foreach (k, _; deps.object)
			{
				string depId = "mod:" ~ k;
				g.ensureNode(depId, NodeKind.module_, k);
				g.addEdge(fixId, depId, EdgeKind.depends_on);
			}
	}
}

private string[] tokenizeWords(string line)
{
	string[] words;
	size_t i = 0;
	while (i < line.length)
	{
		if (isIdentStart(line[i]))
		{
			size_t s = i;
			while (i < line.length && isIdentChar(line[i])) i++;
			words ~= line[s .. i];
		}
		else
		{
			i++;
		}
	}
	return words;
}

private string detectFunctionDef(string line)
{
	if (line.length == 0 || line.endsWith(";"))
		return "";
	auto paren = line.indexOf('(');
	if (paren <= 0)
		return "";
	if (line.startsWith("if") || line.startsWith("for") || line.startsWith("while")
		|| line.startsWith("switch") || line.startsWith("catch") || line.startsWith("assert")
		|| line.startsWith("return") || line.startsWith("foreach") || line.startsWith("unittest"))
		return "";
	if (!line.canFind(")"))
		return "";
	// Must have a return type or `auto`/`void` token before function name, or end with `{`
	if (!line.canFind("{") && !line.endsWith(")"))
		return "";

	size_t end = cast(size_t) paren;
	while (end > 0 && (line[end - 1] == ' ' || line[end - 1] == '\t')) end--;
	size_t start = end;
	while (start > 0 && isIdentChar(line[start - 1])) start--;
	if (start == end)
		return "";
	auto before = line[0 .. start].strip();
	if (before.length == 0 || before.canFind("=") || before.canFind("."))
		return "";
	return line[start .. end];
}

private string[] extractCalls(string line)
{
	string[] calls;
	for (size_t i = 0; i < line.length; i++)
	{
		if (isIdentStart(line[i]))
		{
			size_t s = i;
			while (i < line.length && isIdentChar(line[i])) i++;
			string name = line[s .. i];
			size_t j = i;
			while (j < line.length && (line[j] == ' ' || line[j] == '\t')) j++;
			if (j < line.length && line[j] == '(' && !isKeyword(name))
			{
				// Skip declaration line `void foo(` where name precedes `{` as definition
				auto def = detectFunctionDef(line);
				if (def != name)
					calls ~= name;
			}
		}
	}
	return calls;
}

private string[] extractMutations(string line)
{
	string[] muts;
	for (size_t i = 0; i < line.length; i++)
	{
		if (isIdentStart(line[i]))
		{
			size_t s = i;
			while (i < line.length && isIdentChar(line[i])) i++;
			string name = line[s .. i];
			if (isKeyword(name)) continue;
			size_t j = i;
			while (j < line.length && (line[j] == ' ' || line[j] == '\t')) j++;
			if (j + 1 < line.length && ((line[j] == '+' && line[j + 1] == '+')
				|| (line[j] == '-' && line[j + 1] == '-')
				|| (line[j] == '+' && line[j + 1] == '=')
				|| (line[j] == '-' && line[j + 1] == '=')
				|| (line[j] == '~' && line[j + 1] == '=')))
			{
				muts ~= name;
			}
			else if (j < line.length && line[j] == '=')
			{
				char prev = (j > 0) ? line[j - 1] : '\0';
				char next = (j + 1 < line.length) ? line[j + 1] : '\0';
				// Exclude `==`, `!=`, `<=`, `>=`, `=>`
				if (next != '=' && next != '>' && prev != '!' && prev != '<' && prev != '>' && prev != '=')
					muts ~= name;
			}
		}
	}
	return muts;
}
