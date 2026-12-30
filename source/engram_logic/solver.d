module engram_logic.solver;

import std.algorithm : canFind, sort;
import std.string : startsWith;

import engram_logic.graph;

/// One hop in a defeasible proof chain.
struct ProofStep
{
	string edgeId;
	string from;
	string to;
	EdgeKind kind;
	bool isMacro;
	double edgeReliability;
	RuleLifecycle lifecycle;
	string ruleLabel;
	string[] requiredConditions;
}

/// Result of a cycle-safe defeasible query with provenance semiring accounting.
struct QueryResult
{
	bool proved;
	bool inhibited;
	bool cycleDetected;
	bool needsProposerHandoff;
	string startNode;
	string targetNode;
	ProofStep[] steps;
	/// Edge-ID sequences of alternate valid paths kept for structural degeneracy.
	string[][] backupPaths;
	/// Sequential product (⊗) reliability along the primary proof path.
	double semiringScore = 0.0;
	/// Combined noisy-OR (⊕) score across primary and backup paths.
	double combinedDegeneracyScore = 0.0;
	RuleLifecycle effectiveLifecycle = RuleLifecycle.maybe_rule;
	string[] inhibitingEdges;
	string[] missingConditions;
	string[] validatedConditions;
	size_t nodesVisited;
	size_t edgesVisited;
}

/// Options controlling defeasible search bounds.
struct SolverOptions
{
	size_t maxDepth = 16;
	size_t maxPaths = 8;
	bool preferMacroShortcuts = true;
}

/// Normalize context fact string (strip optional `cond:` prefix) for matching.
@nogc pure nothrow @safe
string normalizeConditionToken(string cond)
{
	if (cond.startsWith("cond:"))
		return cond[5 .. $];
	return cond;
}

/// True when `cond` is satisfied by the active context set.
bool isConditionActive(const(string)[] activeContext, string cond)
{
	auto norm = normalizeConditionToken(cond);
	foreach (c; activeContext)
	{
		if (c == cond || c == norm || normalizeConditionToken(c) == norm)
			return true;
	}
	return false;
}

/// True when an inhibitor node matches active context directly or via an `abstract_guard` abstraction.
bool isInhibitorTriggered(const PropertyGraph g, string inhibitorNodeId, const(string)[] activeContext,
	ref bool[string] guardVisited)
{
	if (isConditionActive(activeContext, inhibitorNodeId))
		return true;

	auto node = g.getNode(inhibitorNodeId);
	if (node is null)
		return false;

	if (node.kind == NodeKind.abstract_guard)
	{
		if (inhibitorNodeId in guardVisited)
			return false;
		guardVisited[inhibitorNodeId] = true;
		foreach (eid; g.incomingIds(inhibitorNodeId))
		{
			auto ie = g.getEdge(eid);
			if (ie is null) continue;
			if (ie.kind == EdgeKind.is_a || ie.kind == EdgeKind.part_of || ie.kind == EdgeKind.causes)
			{
				if (isInhibitorTriggered(g, ie.from, activeContext, guardVisited))
					return true;
			}
		}
	}
	return false;
}

/// Check whether an edge is overridden (defeated) by active `inhibits` or `blocks` edges.
bool isEdgeInhibited(const PropertyGraph g, ref const GraphEdge edge, const(string)[] activeContext,
	out string[] firedInhibitorEdgeIds)
{
	string[] candidateTargets = [edge.id, edge.to];
	if (edge.ruleLabel.length)
		candidateTargets ~= edge.ruleLabel;

	foreach (target; candidateTargets)
	{
		foreach (ieid; g.inhibitorsFor(target))
		{
			auto ie = g.getEdge(ieid);
			if (ie is null) continue;
			bool[string] guardVisited;
			if (isInhibitorTriggered(g, ie.from, activeContext, guardVisited))
			{
				if (!firedInhibitorEdgeIds.canFind(ieid))
					firedInhibitorEdgeIds ~= ieid;
			}
		}
	}
	return firedInhibitorEdgeIds.length > 0;
}

/// Resolve a cycle-safe defeasible path between `fromId` and `targetId`.
QueryResult queryPath(const PropertyGraph g, string fromId, string targetId,
	const(string)[] activeContext = null, SolverOptions opts = SolverOptions.init)
{
	QueryResult res;
	res.startNode = fromId;
	res.targetNode = targetId;

	if (!g.hasNode(fromId) || !g.hasNode(targetId))
		return res;

	if (fromId == targetId)
	{
		res.proved = true;
		res.semiringScore = 1.0;
		res.combinedDegeneracyScore = 1.0;
		res.effectiveLifecycle = RuleLifecycle.verified_rule;
		res.nodesVisited = 1;
		return res;
	}

	struct FoundPath
	{
		ProofStep[] steps;
		double score;
		RuleLifecycle lifecycle;
		string[] validatedConditions;
		bool hasContested;
	}

	FoundPath[] found;
	ProofStep[] current;
	bool[string] onStack;
	string[] allInhibitors;
	string[] allMissing;
	size_t nodesVisited = 0;
	size_t edgesVisited = 0;
	bool cycleDetected = false;

	void dfs(string cur, size_t depth)
	{
		if (found.length >= opts.maxPaths)
			return;
		if (depth > opts.maxDepth)
			return;

		nodesVisited++;
		onStack[cur] = true;
		scope (exit) onStack.remove(cur);

		// Build ordered outgoing list (optionally preferring macro shortcuts first).
		string[] outs = g.outgoingIds(cur).dup;
		if (opts.preferMacroShortcuts && outs.length > 1)
		{
			outs.sort!((a, b) {
				auto ea = g.getEdge(a);
				auto eb = g.getEdge(b);
				bool ma = ea !is null && ea.isMacro;
				bool mb = eb !is null && eb.isMacro;
				if (ma != mb) return ma;
				double ra = ea !is null ? ea.weight.reliability() : 0.0;
				double rb = eb !is null ? eb.weight.reliability() : 0.0;
				return ra > rb;
			});
		}

		foreach (eid; outs)
		{
			auto e = g.getEdge(eid);
			if (e is null || !isTraversableInferenceEdge(e.kind))
				continue;

			edgesVisited++;

			// Cycle safety: never recurse into a node already active on the current DFS stack.
			if (e.to in onStack)
			{
				cycleDetected = true;
				continue;
			}

			// Defeasible non-monotonic override (`inhibits`/`blocks`) suppresses this branch cleanly.
			string[] fired;
			if (isEdgeInhibited(g, *e, activeContext, fired))
			{
				foreach (fid; fired)
					if (!allInhibitors.canFind(fid))
						allInhibitors ~= fid;
				continue;
			}

			// Preconditions check.
			bool condMissing = false;
			foreach (req; e.requiredConditions)
			{
				if (!isConditionActive(activeContext, req))
				{
					condMissing = true;
					if (!allMissing.canFind(req))
						allMissing ~= req;
				}
			}
			if (condMissing)
				continue;

			ProofStep step;
			step.edgeId = e.id;
			step.from = e.from;
			step.to = e.to;
			step.kind = e.kind;
			step.isMacro = e.isMacro;
			step.edgeReliability = e.weight.reliability();
			step.lifecycle = e.weight.lifecycle;
			step.ruleLabel = e.ruleLabel;
			step.requiredConditions = e.requiredConditions.dup;
			current ~= step;

			if (e.to == targetId)
			{
				FoundPath fp;
				fp.steps = current.dup;
				fp.score = 1.0;
				fp.lifecycle = RuleLifecycle.verified_rule;
				fp.hasContested = false;
				foreach (st; current)
				{
					fp.score = semiringExtendScore(fp.score, st.edgeReliability);
					if (st.lifecycle == RuleLifecycle.contested_hypothesis)
					{
						fp.lifecycle = RuleLifecycle.contested_hypothesis;
						fp.hasContested = true;
					}
					else if (st.lifecycle == RuleLifecycle.maybe_rule && fp.lifecycle == RuleLifecycle.verified_rule)
					{
						fp.lifecycle = RuleLifecycle.maybe_rule;
					}
					auto ge = g.getEdge(st.edgeId);
					if (ge !is null)
						foreach (vc; ge.weight.cert.validatedConditions)
							if (!fp.validatedConditions.canFind(vc))
								fp.validatedConditions ~= vc;
				}
				found ~= fp;
			}
			else
			{
				dfs(e.to, depth + 1);
			}

			current.length = current.length - 1;
		}
	}

	dfs(fromId, 0);

	res.nodesVisited = nodesVisited;
	res.edgesVisited = edgesVisited;
	res.cycleDetected = cycleDetected;
	res.inhibitingEdges = allInhibitors;
	res.missingConditions = allMissing;

	if (found.length == 0)
	{
		res.proved = false;
		res.inhibited = (allInhibitors.length > 0);
		return res;
	}

	// Pick highest-reliability path as primary; retain others as structural degeneracy backups.
	found.sort!((a, b) {
		if (a.hasContested != b.hasContested) return !a.hasContested;
		if (a.score != b.score) return a.score > b.score;
		return a.steps.length < b.steps.length;
	});

	res.proved = true;
	res.inhibited = false;
	res.steps = found[0].steps;
	res.semiringScore = found[0].score;
	res.effectiveLifecycle = found[0].lifecycle;
	res.needsProposerHandoff = found[0].hasContested;
	res.validatedConditions = found[0].validatedConditions;

	double combined = found[0].score;
	foreach (i; 1 .. found.length)
	{
		string[] bp;
		foreach (st; found[i].steps)
			bp ~= st.edgeId;
		res.backupPaths ~= bp;
		combined = semiringCombineScore(combined, found[i].score);
	}
	res.combinedDegeneracyScore = combined;
	return res;
}

/// Query reachability of `targetQuery` either from an explicit `fromQuery` or from any non-inhibited root.
QueryResult queryTarget(const PropertyGraph g, string targetQuery,
	const(string)[] activeContext = null, string fromQuery = "",
	SolverOptions opts = SolverOptions.init)
{
	string targetId = g.resolveNode(targetQuery);
	if (targetId.length == 0)
	{
		QueryResult empty;
		empty.targetNode = targetQuery;
		return empty;
	}

	if (fromQuery.length)
	{
		string fromId = g.resolveNode(fromQuery);
		return queryPath(g, fromId, targetId, activeContext, opts);
	}

	// Check if target itself is directly inhibited in current context.
	string[] directInhibs;
	foreach (ieid; g.inhibitorsFor(targetId))
	{
		auto ie = g.getEdge(ieid);
		if (ie is null) continue;
		bool[string] guardVisited;
		if (isInhibitorTriggered(g, ie.from, activeContext, guardVisited))
			directInhibs ~= ieid;
	}
	if (directInhibs.length > 0)
	{
		QueryResult res;
		res.targetNode = targetId;
		res.proved = false;
		res.inhibited = true;
		res.inhibitingEdges = directInhibs;
		return res;
	}

	// Prefer starting from nodes with incoming count 0 (roots/entry points) that can reach target.
	QueryResult best;
	best.targetNode = targetId;
	bool anyInhibited = false;
	string[] seenInhibs;

	string[] candidates;
	foreach (nid; g.nodeOrder)
	{
		if (nid == targetId) continue;
		bool hasTravIn = false;
		foreach (ieid; g.incomingIds(nid))
		{
			auto ie = g.getEdge(ieid);
			if (ie !is null && isTraversableInferenceEdge(ie.kind))
			{
				hasTravIn = true;
				break;
			}
		}
		if (!hasTravIn && g.outgoingIds(nid).length > 0)
			candidates ~= nid;
	}
	if (candidates.length == 0)
	{
		foreach (nid; g.nodeOrder)
			if (nid != targetId && g.outgoingIds(nid).length > 0)
				candidates ~= nid;
	}

	foreach (startId; candidates)
	{
		auto qr = queryPath(g, startId, targetId, activeContext, opts);
		if (qr.inhibited)
		{
			anyInhibited = true;
			foreach (fid; qr.inhibitingEdges)
				if (!seenInhibs.canFind(fid))
					seenInhibs ~= fid;
		}
		if (qr.proved && (!best.proved || qr.semiringScore > best.semiringScore))
			best = qr;
	}

	if (!best.proved)
	{
		// Fallback: isolated target node exists without inhibitors.
		if (anyInhibited)
		{
			best.inhibited = true;
			best.inhibitingEdges = seenInhibs;
		}
		else if (g.incomingIds(targetId).length == 0 && g.outgoingIds(targetId).length == 0)
		{
			best.proved = true;
			best.startNode = targetId;
			best.semiringScore = 0.5;
			best.combinedDegeneracyScore = 0.5;
			best.effectiveLifecycle = RuleLifecycle.maybe_rule;
		}
	}
	return best;
}

/// Record empirical corroboration or contradiction on an edge; returns true if handoff to proposer is triggered.
bool recordEdgeOutcome(PropertyGraph g, string edgeId, string engramId, bool success,
	const(string)[] conditions = null)
{
	auto e = g.getEdgeMut(edgeId);
	if (e is null)
		return false;

	bool handoff = false;
	if (success)
		e.weight.recordCorroboration(engramId, conditions);
	else
		handoff = e.weight.recordContradiction(engramId, conditions);

	// Epistemic grounding edge `observed_in` linking fact/edge target to engram reference.
	string engNode = "engram:" ~ engramId;
	g.ensureNode(engNode, NodeKind.engram_ref, engramId);
	SemiringWeight ew;
	ew.lifecycle = success ? RuleLifecycle.verified_rule : RuleLifecycle.contested_hypothesis;
	ew.cert.addSupport(engramId);
	g.addEdge(e.to, engNode, EdgeKind.observed_in, ew, success ? "pass" : "fail");
	return handoff;
}

/// Count structurally distinct simple paths between `fromId` and `toId` (degeneracy metric).
size_t countDistinctPaths(const PropertyGraph g, string fromId, string toId,
	const(string)[] activeContext = null, size_t maxDepth = 10, size_t maxCount = 8)
{
	SolverOptions opts;
	opts.maxDepth = maxDepth;
	opts.maxPaths = maxCount;
	opts.preferMacroShortcuts = false;
	auto qr = queryPath(g, fromId, toId, activeContext, opts);
	if (!qr.proved)
		return 0;
	return 1 + qr.backupPaths.length;
}
