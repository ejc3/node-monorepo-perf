SHELL := /bin/bash
export NEXT_TELEMETRY_DISABLED := 1
export TURBO_TELEMETRY_DISABLED := 1

# Scale knobs (override on the CLI: make gen APPS=2000 LIBS=300)
APPS ?= 200
LIBS ?= 100
MODULES ?= 16
APP ?= @demo/app-00100
# lockfile-bench's scale matrix; default = the canonical scales the committed
# bench/lockfile-bench.json records (and the only consumer of this variable), so a bare
# `make lockfile-bench` can no longer write a record at non-canonical scale points
SCALES ?= 200:100 1000:200 2000:300

.PHONY: help gen gen-versioned gen-fleet fleet-verify fleet-gate-bench typecheck-whole fleet-chart install graph build typecheck typecheck-warm focus prune bench sweep chart comparison-chart scale-chart net-cache-chart figures check-records deploy-vercel diamond per-app registry-resolution install-bench build-bench lockfile-bench lib-rev-bench tsgo-scale-table-bench monolith vizdash gym-setup gym-scaling gym-climb gym-record gym-canonical gym-selftest route-planner-build route-planner-bench route-planner-fixes route-planner-figures route-planner-test review-gate test-review-gate merge-pr clean

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | sort | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2}'

gen: ## Generate the workspace (APPS/LIBS/MODULES)
	node scripts/generate.mjs --apps $(APPS) --libs $(LIBS) --modules $(MODULES) --clean

install: ## Install the workspace
	pnpm install

graph: ## Print turbo task-graph size
	pnpm exec turbo run build --dry=json | node -e 'let s="";process.stdin.on("data",d=>s+=d).on("end",()=>{const j=JSON.parse(s);console.log("build tasks:",j.tasks.length)})'

build: ## Build everything (careful at 10k!)
	pnpm exec turbo run build

typecheck: ## Typecheck everything (cold)
	pnpm exec turbo run typecheck

typecheck-warm: typecheck ## Typecheck twice to show warm cache
	pnpm exec turbo run typecheck

focus: ## Task-time focus: build one APP + its lib closure
	pnpm exec turbo run build --filter=$(APP)...

prune: ## Artifact-time focus: minimal subtree for one APP
	pnpm exec turbo prune $(APP) --docker

bench: ## Run the full benchmark at APPS/LIBS
	node scripts/measure.mjs --label $(APPS)x$(LIBS) --apps $(APPS) --libs $(LIBS) --modules $(MODULES) --fs-stats

chart: ## Render charts from bench/results.json
	node scripts/chart.mjs

comparison-chart: ## Render the tool head-to-head heatmap SVG + high-res PNG from the comparison benches
	node scripts/comparison-chart.mjs

scale-chart: ## Render the million-module checker heat chart SVG + high-res PNG from the scale benches
	node scripts/scale-chart.mjs

net-cache-chart: ## Render the remote-cache network-cost heat chart SVG + high-res PNG from ci-cache-network-bench.json
	node scripts/net-cache-chart.mjs

gen-versioned: ## Generate with semver versions + workspace:^x.y.z specifiers
	node scripts/generate.mjs --apps $(APPS) --libs $(LIBS) --modules $(MODULES) --versioned --clean

gen-fleet: ## Generate the measured production-fleet shape (30k apps / 460 libs; APPS= to scale)
	node scripts/generate.mjs --preset fleet $(if $(filter command line,$(origin APPS)),--apps $(APPS),) --clean

typecheck-whole: ## One-command whole-workspace type gate (single tsgo program from source)
	node scripts/whole-typecheck.mjs

fleet-chart: ## Render the fleet-scale infographic SVG + high-res PNG from the fleet bench JSONs
	node scripts/fleet-chart.mjs

figures: ## Render the mechanism figures (sliced gate, blast radius, O(repo) vs O(closure), save loop, freshness gate, linker layouts, Next under PnP, remote cache) SVG + PNG
	node scripts/figures.mjs

check-records: ## Fail if a bench record names a filesystem location outside the documented ones
	node scripts/check-record-paths.mjs --selftest && node scripts/check-record-paths.mjs

fleet-verify: ## Recompute the generated tree's graph metrics vs the fleet targets -> bench/fleet-shape.json
	node scripts/fleet-shape-verify.mjs --expect fleet

fleet-gate-bench: ## optimal-stack gate (bun+tsgo+oxlint+turbo) on the fleet shape -> bench/fleet-gate-bench.json
	node scripts/optimal-gate-bench.mjs fleet

sweep: ## Run the full scaling sweep (200 -> 20k) -> bench/results.json
	node scripts/sweep.mjs

deploy-vercel: ## Deploy APP to Vercel (pruned subtree, cloud build) + time it
	node scripts/deploy-vercel.mjs --app $(APP) --prod

diamond: ## Publish to CodeArtifact + show diamond deps + workspace override collapse
	bash scripts/diamond-demo.sh

per-app: ## Per-app workspaces: transitive per-app divergence + workspace:^ pack rewrite (live, CodeArtifact)
	bash scripts/per-app-workspace-demo.sh

registry-resolution: ## Resolution cases a/b/c: registry vs override vs workspace:* (live, CodeArtifact)
	bash scripts/registry-resolution-demo.sh

# no SCALES passthrough: the script's own default is the canonical scale matrix the docs
# and the comparison chart cite; any other scales write install-bench.partial.json
install-bench: ## pnpm (isolated+hoisted) vs bun vs yarn 4 (nm+PnP) install at the canonical scales
	node scripts/install-bench.mjs

build-bench: ## full Next vs Vite build at APPS/LIBS
	node scripts/build-bench.mjs $(APPS) $(LIBS)

lockfile-bench: ## decompose install: resolve (--lockfile-only) vs verify vs full, per SCALES
	node scripts/lockfile-bench.mjs "$(SCALES)"

lib-rev-bench: ## rev a universal lib: workspace-dep vs npm-dep cost, tsc vs tsgo (APPS:LIBS)
	node scripts/lib-rev-bench.mjs $(APPS):$(LIBS)

tsgo-scale-table-bench: ## whole-program tsgo cold typecheck across the README scales -> bench/tsgo-scale-table.json
	node scripts/tsgo-scale-table-bench.mjs

# Turbopack whole-app module graph gym (TURBOPACK-GRAPH.md). GYM_ROOT (required) is a
# scratch directory for the next.js clone, cargo targets, bindings, apps and run outputs. GYM_HOST runs the
# A/B and scaling steps on a machine defined in scripts/turbopack-gym/hosts.local.json.
GYM_HOST ?=
monolith: ## Generate the one-large-app shape of vercel/next.js#98043 into ./monolith
	node scripts/monolith-gen.mjs --out monolith --clean

vizdash: ## Generate the same scale as a data-visualization app with npm dependencies into ./vizdash-app
	node scripts/vizdash-gen.mjs --out vizdash-app --clean

gym-setup: ## Clone next.js, build the base binding, generate + install the gym apps (GYM_ROOT)
	node scripts/turbopack-gym/setup.mjs $(if $(GYM_HOST),--host $(GYM_HOST),)

gym-scaling: ## Turbopack graph phase vs lane size (8..all cores), one build at a time
	node scripts/turbopack-gym/scaling.mjs $(if $(GYM_HOST),--host $(GYM_HOST),)

gym-climb: ## Evaluate queued candidates (bench/turbopack-gym/candidates) against the incumbent
	node scripts/turbopack-gym/climb.mjs $(if $(GYM_HOST),--host $(GYM_HOST),)

gym-canonical: ## Re-measure both Turbopack graph records from the tracked patches (bindings, A/Bs, scaling, record)
	node scripts/turbopack-gym/canonical.mjs $(if $(GYM_HOST),--host $(GYM_HOST),)

gym-selftest: ## Lock and output-fingerprint self-tests for the gym (BUILDS=1 adds the build-based fingerprint test)
	node scripts/turbopack-gym/selftest.mjs $(if $(BUILDS),--builds,)

gym-record: ## Write bench/turbopack-graph-{ab,scaling}.json from one canonical run's raw logs (TAG=<canonical tag>)
	node scripts/turbopack-gym/canonical.mjs --only record --tag $(TAG) $(if $(GYM_HOST),--host $(GYM_HOST),)

# Route planner (ROUTE-PLANNER.md): one TypeScript workload in twelve engines. ROUTE_ROOT (required)
# is a scratch directory for the Hermes sources and builds, the cargo target and every engine's build.
route-planner-build: ## Build every route-planner engine (Rust, Scriptc, Hermes from source) into ROUTE_ROOT
	node scripts/route-planner/build.mjs

route-planner-bench: ## Every engine on every trip -> bench/route-planner-bench.json (after route-planner-build)
	node scripts/route-planner/bench.mjs

route-planner-fixes: ## What each planner fix bought -> bench/route-planner-fixes.json (after route-planner-build)
	node scripts/route-planner/fixes.mjs

route-planner-figures: ## Render the route-planner figures SVG + PNG and their tables in ROUTE-PLANNER.md
	node scripts/route-planner-figures.mjs

route-planner-test: ## The planner's unit tests (TypeScript and Rust) and type check
	node --test route-planner/engine/test/*.test.ts
	node --test scripts/route-planner/*.test.mjs
	cd route-planner && node_modules/.bin/tsc --noEmit -p engine/tsconfig.json && node_modules/.bin/tsc --noEmit -p engine/tsconfig.test.json && node_modules/.bin/tsc --noEmit -p tsconfig.json
	cd route-planner/engine-rs && cargo test --release --locked && cargo fmt --check && cargo clippy --release --locked --all-targets -- -D warnings

# Merge gate (AGENTS.md "Reviewing Each Commit"). Each login here must have reviewed the PR
# head; keep in sync with REQUIRE_HEAD_REVIEW_FROM in .github/workflows/review-gate.yml.
REVIEW_GATE_REQUIRED ?= chatgpt-codex-connector

review-gate: ## Run the PR merge gate the review-gate status runs: make review-gate PR=<n>
	@test -n "$(PR)" || { echo "usage: make review-gate PR=<number>" >&2; exit 2; }
	REQUIRE_HEAD_REVIEW_FROM="$(REVIEW_GATE_REQUIRED)" .claude/skills/pr-review-gate/check-review-threads.sh "$(PR)"

merge-pr: ## Merge a PR only if the gate is CLEAR for its exact head: make merge-pr PR=<n>
	@test -n "$(PR)" || { echo "usage: make merge-pr PR=<number>" >&2; exit 2; }
	REQUIRE_HEAD_REVIEW_FROM="$(REVIEW_GATE_REQUIRED)" .claude/skills/pr-review-gate/merge-pr.sh "$(PR)"

test-review-gate: ## Run the merge gate's test harness
	bash .claude/skills/pr-review-gate/test-check-review-threads.sh

clean: ## Reset worktree: restore patched tracked files, wipe generated tree + bench scratch (add KILL=1 to stop strays)
	node scripts/clean-state.mjs --wipe $(if $(KILL),--kill,)
	rm -rf examples/diamond
