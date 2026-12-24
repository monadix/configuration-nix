/**
 * OpenCode Go: live-authoritative model catalog at Pi startup.
 *
 * The awaited extension factory fetches the public model list once and registers a complete
 * `opencode-go` provider whose chat catalog is that snapshot. Authentication, streaming and
 * header behavior are the bundled provider's; only the synchronous catalog getters are replaced.
 *
 * - HTTP 200 with usable chat rows: live chat IDs, names and metadata replace the bundled rows,
 *   plus the explicit pin below. Bundled wire fields the endpoint does not advertise (compat,
 *   thinking map, input limits) are kept when the API route is unchanged.
 * - Any discovery failure: the bundled chat catalog, unpruned. No snapshot is persisted, so a
 *   failed reload returns to the full built-in list and `/reload` retries the fetch.
 * - `PI_OFFLINE` skips discovery.
 *
 * `PI_OPENCODE_GO_DISCOVERY_URL` overrides the discovery endpoint (tests only; the request is
 * anonymous, and model routes are pinned to the OpenCode Go hosts below).
 */
import type { Api, Model, ModelCost, Provider } from "@earendil-works/pi-ai";
import { builtinProviders } from "@earendil-works/pi-ai/providers/all";
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";

const ID = "opencode-go";
const GO = "https://opencode.ai/inference/go";
const MODELS_URL = process.env.PI_OPENCODE_GO_DISCOVERY_URL ?? `${GO}/openai/v1/models`;
const TIMEOUT_MS = 2500;
// Verified callable and billed like `step-5` but unlisted; migrate callers, then remove it
// deliberately. Never drop it merely because the endpoint lists `step-5`.
const PINNED_ALIAS = "step-5-preview";

const ROUTES = [
	{ key: "messages", api: "anthropic-messages", wireBase: `${GO}/anthropic/v1`, baseUrl: `${GO}/anthropic` },
	{ key: "generate-content", api: "google-generative-ai", wireBase: `${GO}/google/v1beta`, baseUrl: `${GO}/google/v1beta` },
	{ key: "chat-completions", api: "openai-completions", wireBase: `${GO}/openai/v1`, baseUrl: `${GO}/openai/v1` },
	{ key: "responses", api: "openai-responses", wireBase: `${GO}/openai/v1`, baseUrl: `${GO}/openai/v1` },
] as const;

type Obj = Record<string, unknown>;
type Chat = Model<Api>;

const obj = (x: unknown): Obj | undefined =>
	x !== null && typeof x === "object" && !Array.isArray(x) ? (x as Obj) : undefined;
const positiveInt = (x: unknown): x is number => typeof x === "number" && Number.isSafeInteger(x) && x > 0;
const rate = (x: unknown): x is number => typeof x === "number" && Number.isFinite(x) && x >= 0;

/** Only fixed strings and status codes are ever put in this message; never remote values. */
class CatalogError extends Error {}

function baseCost(row: Obj): ModelCost {
	const text = obj(obj(row.cost)?.text);
	const input = obj(text?.input);
	const output = obj(text?.output);
	const cache = obj(input?.cache);
	const inPrice = input?.price;
	const outPrice = output?.price;
	const read = cache?.read ?? 0;
	const write = cache?.write;
	const byTtl = obj(write);
	// Scalar accounting needs one cache-write rate; use the advertised short retention.
	const cacheWrite = write === undefined ? 0 : byTtl ? (byTtl["5m"] ?? byTtl["30m"]) : write;
	if (!rate(inPrice) || !rate(outPrice) || !rate(read) || !rate(cacheWrite)) {
		throw new CatalogError("invalid or unsupported model rates");
	}
	return { input: inPrice, output: outPrice, cacheRead: read, cacheWrite };
}

function mapChat(row: Obj, id: string, known: ReadonlyMap<string, Chat>): Chat {
	const previous = known.get(id);
	const advertised = obj(row.api);
	const candidates = ROUTES.filter((route) => {
		const base = obj(advertised?.[route.key])?.base_url;
		return typeof base === "string" && base.replace(/\/$/, "") === route.wireBase;
	});
	const route =
		candidates.find((entry) => entry.api === previous?.api) ??
		candidates.find((entry) => entry.key === row.recommended_api) ??
		(candidates.length === 1 ? candidates[0] : undefined);
	if (!route) throw new CatalogError("unsupported or ambiguous chat route");

	const modalities = obj(row.modalities)?.input;
	const limits = obj(row.limit);
	const contextWindow = limits?.context;
	const maxTokens = limits?.output;
	const reasoning = obj(obj(row.capabilities)?.reasoning)?.supported;
	if (
		!Array.isArray(modalities) ||
		!modalities.every((value) => typeof value === "string") ||
		!modalities.includes("text") ||
		!positiveInt(contextWindow) ||
		!positiveInt(maxTokens) ||
		typeof reasoning !== "boolean"
	) {
		throw new CatalogError("incomplete model metadata");
	}
	const image = modalities.some((value) => (value as string).startsWith("image/"));
	const model: Chat = {
		type: "chat",
		provider: ID,
		id,
		name: typeof row.name === "string" && row.name.trim() ? row.name : (previous?.name ?? id),
		api: route.api,
		baseUrl: route.baseUrl,
		input: image ? ["text", "image"] : ["text"],
		cost: { ...(previous?.cost ?? {}), ...baseCost(row) },
		contextWindow,
		maxTokens,
		reasoning,
	};
	// Live fields override bundled values. Keep curated bundled fields the endpoint does not
	// advertise when the API route is unchanged.
	if (previous?.api === route.api) {
		const merged: Chat = { ...previous, ...model };
		if (!image) delete merged.inputLimits;
		return merged;
	}
	// Reuse the existing Go image envelope instead of arbitrary fields from the response.
	if (image) model.inputLimits = known.get("claude-haiku-5-5")?.inputLimits;
	if (route.api === "openai-completions") {
		// Go chat probes accept max_tokens; the bundled Go chat rows use this wire profile.
		model.compat = {
			supportsStore: false,
			supportsDeveloperRole: false,
			supportsStrictMode: true,
			maxTokensField: "max_tokens",
		};
	}
	return model;
}

async function fetchLive(known: ReadonlyMap<string, Chat>): Promise<Chat[]> {
	let response: Response;
	try {
		response = await fetch(MODELS_URL, {
			headers: { accept: "application/json" },
			signal: AbortSignal.timeout(TIMEOUT_MS),
		});
	} catch (error) {
		throw new CatalogError(error instanceof Error && error.name === "TimeoutError" ? "timeout" : "network error");
	}
	if (response.status !== 200) throw new CatalogError(`http ${response.status}`);
	let payload: unknown;
	try {
		payload = await response.json();
	} catch {
		throw new CatalogError("unparseable response");
	}
	const rows = obj(payload)?.data;
	if (!Array.isArray(rows)) throw new CatalogError("malformed payload");
	const chats: Obj[] = [];
	const seen = new Set<string>();
	for (const row of rows) {
		const entry = obj(row);
		if (!entry || typeof entry.type !== "string") throw new CatalogError("malformed payload");
		if (entry.type !== "chat") continue;
		const id = entry.id;
		if (typeof id !== "string" || !id.trim()) throw new CatalogError("malformed chat row");
		if (seen.has(id)) throw new CatalogError("duplicate chat ids");
		seen.add(id);
		chats.push(entry);
	}
	// The pin alone is not a live publication.
	if (chats.length === 0) throw new CatalogError("no chat rows");
	const models = chats.map((row) => mapChat(row, row.id as string, known));
	const pinned = known.get(PINNED_ALIAS);
	if (pinned && !seen.has(PINNED_ALIAS)) models.push({ ...pinned });
	return models;
}

function chatModels(provider: Provider): Chat[] {
	const models = provider.getAllModels?.() ?? provider.getModels();
	return models.filter((model) => (model.type ?? "chat") === "chat") as Chat[];
}

export default async function (pi: ExtensionAPI): Promise<void> {
	const builtin = builtinProviders().find((provider) => provider.id === ID);
	if (!builtin) {
		console.error(`[opencode-live] bundled ${ID} provider missing; left untouched`);
		return;
	}
	const known = new Map(chatModels(builtin).map((model) => [model.id, model]));
	let catalog = [...known.values()];
	if (process.env.PI_OFFLINE === undefined) {
		try {
			catalog = await fetchLive(known);
		} catch (error) {
			const category = error instanceof CatalogError ? error.message : "unexpected failure";
			console.error(`[opencode-live] live catalog unavailable (${category}); using bundled catalog`);
		}
	}
	const base = builtin as Provider;
	const provider: Provider = {
		...base,
		getModels: () => catalog,
		getAllModels: () => catalog,
	};
	pi.registerProvider(provider);
}
