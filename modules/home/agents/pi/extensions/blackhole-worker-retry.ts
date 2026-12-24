/**
 * Apply Pi's normal retry policy to pi-blackhole's background workers.
 *
 * pi-blackhole calls `modelRegistry.streamSimple` directly for its observer,
 * reflector and dropper workers, bypassing Pi's agent-session retry loop. Those
 * calls are distinguishable by their `sessionId` cache keys (`om:<stage>:...`).
 * This extension wraps only those calls, buffers failed attempts, and retries
 * transient provider errors with the configured `retry.*` settings. Every other
 * model call passes through unchanged.
 */
import {
  createAssistantMessageEventStream,
  retryAssistantCall,
  type Api,
  type AssistantMessage,
  type AssistantMessageEventStream,
  type Model,
  type RetryPolicy,
} from "@earendil-works/pi-ai";
import type { ExtensionAPI, ModelRegistry } from "@earendil-works/pi-coding-agent";

type StreamSimple = ModelRegistry["streamSimple"];
type StreamOptions = Parameters<StreamSimple>[2];

const WORKER_SESSION = /^om:(?:observer|reflector|dropper):/;
const WRAPPER_STATE: unique symbol = Symbol("blackhole-worker-retry");
const DEFAULT_ENABLED = true;
const DEFAULT_MAX_RETRIES = 3;
const DEFAULT_BASE_DELAY_MS = 2_000;
const DEFAULT_MAX_AGENT_DELAY_MS = 60_000;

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

function isWorkerCall(options: StreamOptions): boolean {
  const sessionId = (options as { sessionId?: unknown } | undefined)?.sessionId;
  return typeof sessionId === "string" && WORKER_SESSION.test(sessionId);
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

function streamWithRetry(
  original: StreamSimple,
  model: Model<Api>,
  context: Parameters<StreamSimple>[1],
  options: StreamOptions,
  pi: ExtensionAPI,
): AssistantMessageEventStream {
  const out = createAssistantMessageEventStream();
  const signal = options?.signal;

  void (async () => {
    const produce = async (): Promise<AssistantMessage> => {
      try {
        const attemptOptions = options ? { ...options } : undefined;
        return await original(model, context, attemptOptions).result();
      } catch (error) {
        return errorAssistantMessage(model, error, signal);
      }
    };

    let message: AssistantMessage;
    try {
      message = await retryAssistantCall(produce, readRetryPolicy(pi), signal);
    } catch (error) {
      message = errorAssistantMessage(model, error, signal);
    }

    if (message.stopReason === "error" || message.stopReason === "aborted") {
      out.push({ type: "error", reason: message.stopReason, error: message });
    } else if (message.stopReason !== "pending") {
      out.push({ type: "done", reason: message.stopReason, message });
    } else {
      out.push({
        type: "error",
        reason: "error",
        error: {
          ...message,
          stopReason: "error",
          errorMessage: message.errorMessage ?? "provider returned pending without a final response",
        },
      });
    }
  })();

  return out;
}

function install(registry: ModelRegistry, pi: ExtensionAPI): void {
  const stateful = registry as RegistryWithState;
  const original = stateful[WRAPPER_STATE]?.original ?? registry.streamSimple.bind(registry);
  stateful[WRAPPER_STATE] = { original };
  (registry as { streamSimple: StreamSimple }).streamSimple = (model, context, options) => {
    if (!isWorkerCall(options)) return original(model, context, options);
    return streamWithRetry(original, model, context, options, pi);
  };
}

export default function (pi: ExtensionAPI): void {
  pi.on("session_start", (_event, ctx) => {
    install(ctx.modelRegistry, pi);
  });
}
