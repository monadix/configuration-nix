/**
 * Route pi-blackhole's background workers to provider-aware role chains and
 * apply Pi's normal retry policy to each candidate.
 *
 * pi-blackhole calls `modelRegistry.streamSimple` directly for its observer,
 * reflector and dropper workers, bypassing Pi's agent-session retry loop. Those
 * calls are distinguishable by their `sessionId` cache keys (`om:<stage>:...`).
 * This extension selects a role chain for the active provider, retries each
 * candidate with the configured `retry.*` settings, and moves to the next
 * candidate after all retries fail. Every other model call passes through
 * unchanged.
 */
import { readFileSync } from "node:fs";
import { homedir } from "node:os";
import { join } from "node:path";
import {
  createAssistantMessageEventStream,
  retryAssistantCall,
  type Api,
  type AssistantMessage,
  type AssistantMessageEventStream,
  type Model,
  type RetryPolicy,
  type ThinkingLevel,
} from "@earendil-works/pi-ai";
import type { ExtensionAPI, ModelRegistry } from "@earendil-works/pi-coding-agent";

type StreamSimple = ModelRegistry["streamSimple"];
type StreamOptions = Parameters<StreamSimple>[2];
type StreamContext = Parameters<StreamSimple>[1];

const WORKER_SESSION = /^om:(observer|reflector|dropper):/;
const WRAPPER_STATE: unique symbol = Symbol("blackhole-worker-retry");
const CONFIG_ENV = "PI_BLACKHOLE_WORKER_ROLES";
const DEFAULT_CONFIG_FILE = "blackhole-worker-roles.json";
const DEFAULT_ENABLED = true;
const DEFAULT_MAX_RETRIES = 3;
const DEFAULT_BASE_DELAY_MS = 2_000;
const DEFAULT_MAX_AGENT_DELAY_MS = 60_000;

interface WorkerCandidate {
  provider: string;
  id: string;
  thinking?: string;
}

type WorkerRoles = Record<string, Record<string, WorkerCandidate[]>>;

interface WorkerRouter {
  roles: WorkerRoles;
  activeProvider?: string;
}

interface WrapperState {
  original: StreamSimple;
}

type RegistryWithState = ModelRegistry & {
  [WRAPPER_STATE]?: WrapperState;
};

interface RetrySettingsLike {
  enabled?: unknown;
  maxRetries?: unknown;
  baseDelayMs?: unknown;
  maxAgentDelayMs?: unknown;
}

function isRecord(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function nonNegativeNumber(value: unknown, fallback: number): number {
  return typeof value === "number" && Number.isFinite(value) && value >= 0 ? value : fallback;
}

function readRetryPolicy(pi: ExtensionAPI): RetryPolicy {
  const settings = pi.getSettings() as { retry?: RetrySettingsLike };
  const retry = settings.retry;
  return {
    enabled: typeof retry?.enabled === "boolean" ? retry.enabled : DEFAULT_ENABLED,
    maxRetries: Math.floor(nonNegativeNumber(retry?.maxRetries, DEFAULT_MAX_RETRIES)),
    baseDelayMs: nonNegativeNumber(retry?.baseDelayMs, DEFAULT_BASE_DELAY_MS),
    maxAgentDelayMs: nonNegativeNumber(retry?.maxAgentDelayMs, DEFAULT_MAX_AGENT_DELAY_MS),
  };
}

function configPath(): string {
  const override = process.env[CONFIG_ENV]?.trim();
  if (override) return override;
  const agentDir = process.env.PI_CODING_AGENT_DIR?.trim() || join(homedir(), ".pi", "agent");
  return join(agentDir, DEFAULT_CONFIG_FILE);
}

function parseWorkerRoles(raw: unknown): WorkerRoles {
  if (!isRecord(raw) || !isRecord(raw.roles)) return {};
  const roles: WorkerRoles = {};
  for (const [role, providersRaw] of Object.entries(raw.roles)) {
    if (!isRecord(providersRaw)) continue;
    const providers: Record<string, WorkerCandidate[]> = {};
    for (const [provider, candidatesRaw] of Object.entries(providersRaw)) {
      if (!Array.isArray(candidatesRaw)) continue;
      const candidates: WorkerCandidate[] = [];
      for (const candidateRaw of candidatesRaw) {
        if (!isRecord(candidateRaw)) continue;
        const providerId = candidateRaw.provider;
        const modelId = candidateRaw.id;
        if (typeof providerId !== "string" || typeof modelId !== "string") continue;
        const candidate: WorkerCandidate = { provider: providerId, id: modelId };
        if (typeof candidateRaw.thinking === "string" && candidateRaw.thinking.length > 0) {
          candidate.thinking = candidateRaw.thinking;
        }
        candidates.push(candidate);
      }
      if (candidates.length > 0) providers[provider] = candidates;
    }
    roles[role] = providers;
  }
  return roles;
}

function loadWorkerRoles(): WorkerRoles {
  const path = configPath();
  try {
    return parseWorkerRoles(JSON.parse(readFileSync(path, "utf8")));
  } catch (error) {
    if ((error as NodeJS.ErrnoException).code !== "ENOENT") {
      console.warn(
        `blackhole-worker-retry: failed to load ${path}: ${error instanceof Error ? error.message : String(error)}`,
      );
    }
    return {};
  }
}

function providerOf(value: unknown): string | undefined {
  if (!isRecord(value)) return undefined;
  return typeof value.provider === "string" && value.provider.length > 0 ? value.provider : undefined;
}

function workerRoleOf(options: StreamOptions): string | undefined {
  const sessionId = (options as { sessionId?: unknown } | undefined)?.sessionId;
  if (typeof sessionId !== "string") return undefined;
  return WORKER_SESSION.exec(sessionId)?.[1];
}

function candidateList(
  roles: WorkerRoles,
  role: string,
  activeProvider: string | undefined,
): WorkerCandidate[] {
  const providers = roles[role];
  if (!providers) return [];
  if (activeProvider) {
    const exact = providers[activeProvider];
    if (exact && exact.length > 0) return exact;
  }
  return providers["*"] ?? [];
}

function errorAssistantMessage(
  model: Model<Api>,
  error: unknown,
  signal: AbortSignal | undefined,
): AssistantMessage {
  const aborted = signal?.aborted === true;
  return {
    role: "assistant",
    content: [],
    api: model.api,
    provider: model.provider,
    model: model.id,
    usage: {
      input: 0,
      output: 0,
      cacheRead: 0,
      cacheWrite: 0,
      totalTokens: 0,
      cost: { input: 0, output: 0, cacheRead: 0, cacheWrite: 0, total: 0 },
    },
    stopReason: aborted ? "aborted" : "error",
    ...(aborted ? {} : { errorMessage: error instanceof Error ? error.message : String(error) }),
    timestamp: Date.now(),
  };
}

function optionsForCandidate(
  options: StreamOptions,
  requestedModel: Model<Api>,
  targetModel: Model<Api>,
  candidate: WorkerCandidate,
): StreamOptions {
  const attempt: Record<string, unknown> = options ? { ...options } : {};
  if (targetModel.provider !== requestedModel.provider || targetModel.id !== requestedModel.id) {
    delete attempt.apiKey;
    delete attempt.headers;
    delete attempt.env;
    delete attempt.transformHeaders;
    attempt.model = targetModel;
  }
  if (typeof attempt.maxTokens === "number" && targetModel.maxTokens > 0) {
    attempt.maxTokens = Math.min(attempt.maxTokens, targetModel.maxTokens);
  }
  if (candidate.thinking === "off") {
    delete attempt.reasoning;
  } else if (typeof candidate.thinking === "string" && candidate.thinking.length > 0) {
    attempt.reasoning = candidate.thinking as ThinkingLevel;
  }
  return attempt as StreamOptions;
}

function streamWithRouting(
  original: StreamSimple,
  registry: ModelRegistry,
  requestedModel: Model<Api>,
  context: StreamContext,
  options: StreamOptions,
  pi: ExtensionAPI,
  role: string,
  router: WorkerRouter,
): AssistantMessageEventStream {
  const out = createAssistantMessageEventStream();
  const signal = options?.signal;
  const activeProvider = router.activeProvider;
  const candidates = candidateList(router.roles, role, activeProvider);

  void (async () => {
    const policy = readRetryPolicy(pi);
    let finalMessage: AssistantMessage | undefined;

    const configured = candidates.length > 0
      ? candidates
      : [{ provider: requestedModel.provider, id: requestedModel.id }];

    for (const candidate of configured) {
      if (signal?.aborted) {
        finalMessage = errorAssistantMessage(requestedModel, new Error("aborted"), signal);
        break;
      }

      const targetModel = registry.find(candidate.provider, candidate.id);
      if (!targetModel) {
        finalMessage = errorAssistantMessage(
          requestedModel,
          new Error(`worker model not found: ${candidate.provider}/${candidate.id}`),
          signal,
        );
        continue;
      }

      const candidateOptions = optionsForCandidate(options, requestedModel, targetModel, candidate);
      const produce = async (): Promise<AssistantMessage> => {
        try {
          const attemptOptions = { ...(candidateOptions as Record<string, unknown>) };
          return await original(targetModel, context, attemptOptions as StreamOptions).result();
        } catch (error) {
          return errorAssistantMessage(targetModel, error, signal);
        }
      };

      try {
        finalMessage = await retryAssistantCall(produce, policy, signal);
      } catch (error) {
        finalMessage = errorAssistantMessage(targetModel, error, signal);
      }

      if (finalMessage.stopReason !== "error") break;
    }

    if (!finalMessage) {
      finalMessage = errorAssistantMessage(
        requestedModel,
        new Error("no worker model candidates configured"),
        signal,
      );
    }

    if (finalMessage.stopReason === "error" || finalMessage.stopReason === "aborted") {
      out.push({ type: "error", reason: finalMessage.stopReason, error: finalMessage });
    } else if (finalMessage.stopReason !== "pending") {
      out.push({ type: "done", reason: finalMessage.stopReason, message: finalMessage });
    } else {
      out.push({
        type: "error",
        reason: "error",
        error: {
          ...finalMessage,
          stopReason: "error",
          errorMessage: finalMessage.errorMessage ?? "provider returned pending without a final response",
        },
      });
    }
  })();

  return out;
}

function install(registry: ModelRegistry, pi: ExtensionAPI, router: WorkerRouter): void {
  const stateful = registry as RegistryWithState;
  const original = stateful[WRAPPER_STATE]?.original ?? registry.streamSimple.bind(registry);
  stateful[WRAPPER_STATE] = { original };
  (registry as { streamSimple: StreamSimple }).streamSimple = (model, context, options) => {
    const role = workerRoleOf(options);
    if (!role) return original(model, context, options);
    return streamWithRouting(original, registry, model, context, options, pi, role, router);
  };
}

export default function (pi: ExtensionAPI): void {
  const router: WorkerRouter = { roles: {} };

  pi.on("session_start", (_event, ctx) => {
    router.roles = loadWorkerRoles();
    router.activeProvider = providerOf(ctx.model);
    install(ctx.modelRegistry, pi, router);
  });

  pi.on("model_select", (event, ctx) => {
    router.activeProvider = providerOf(event.model) ?? providerOf(ctx.model) ?? router.activeProvider;
  });
}
