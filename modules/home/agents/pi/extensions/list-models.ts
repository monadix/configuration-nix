/**
 * `list_models` tool: the live Pi model registry with the same fuzzy search and table as
 * `pi --list-models [search]`.
 */
import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { fuzzyFilter } from "@earendil-works/pi-tui";
import { Type } from "typebox";

function formatTokenCount(count: number): string {
	if (count >= 1_000_000) {
		const millions = count / 1_000_000;
		return millions % 1 === 0 ? `${millions}M` : `${millions.toFixed(1)}M`;
	}
	if (count >= 1_000) {
		const thousands = count / 1_000;
		return thousands % 1 === 0 ? `${thousands}K` : `${thousands.toFixed(1)}K`;
	}
	return count.toString();
}

export default function (pi: ExtensionAPI): void {
	pi.registerTool({
		name: "list_models",
		label: "List Models",
		description:
			"List available Pi models from the live model registry, optionally filtered with the same fuzzy search as `pi --list-models [search]`. Shows provider, model id, context, max output, thinking and image support.",
		promptSnippet: "List available Pi models (live registry), optionally filtered by a fuzzy search term",
		promptGuidelines: [
			"Use list_models to discover exact provider/model ids in the live Pi registry before choosing a model or spawning a subagent; pass search to filter like `pi --list-models [search]`.",
		],
		parameters: Type.Object({
			search: Type.Optional(
				Type.String({
					description:
						"Optional fuzzy search pattern, same as `pi --list-models [search]` (matches provider, id and label)",
				}),
			),
		}),
		async execute(_toolCallId, params, signal, _onUpdate, ctx) {
			try {
				await ctx.modelRegistry.refresh?.({ allowNetwork: false, signal });
			} catch {
				// Keep the currently loaded registry snapshot if a refresh fails.
			}
			const models = [...ctx.modelRegistry.getAvailable()];
			const search = params.search?.trim();
			if (models.length === 0) {
				return {
					content: [
						{ type: "text", text: "No models available. Use /login to log into a provider via OAuth or API key." },
					],
					details: { count: 0, search: search || undefined },
				};
			}
			const filtered = search
				? fuzzyFilter(models, search, (model) => `${model.provider} ${model.id}${model.label ? ` ${model.label}` : ""}`)
				: models;
			if (filtered.length === 0) {
				return {
					content: [{ type: "text", text: `No models matching "${search}"` }],
					details: { count: 0, search },
				};
			}
			filtered.sort(
				(left, right) =>
					left.provider.localeCompare(right.provider) ||
					(left.rank ?? 0) - (right.rank ?? 0) ||
					left.id.localeCompare(right.id),
			);
			const rows = filtered.map((model) => ({
				provider: model.provider,
				model: model.id,
				context: formatTokenCount(model.contextWindow),
				maxOut: formatTokenCount(model.maxTokens),
				thinking: model.reasoning ? "yes" : "no",
				images: model.input.includes("image") ? "yes" : "no",
			}));
			const headers = {
				provider: "provider",
				model: "model",
				context: "context",
				maxOut: "max-out",
				thinking: "thinking",
				images: "images",
			};
			const widths = {
				provider: Math.max(headers.provider.length, ...rows.map((row) => row.provider.length)),
				model: Math.max(headers.model.length, ...rows.map((row) => row.model.length)),
				context: Math.max(headers.context.length, ...rows.map((row) => row.context.length)),
				maxOut: Math.max(headers.maxOut.length, ...rows.map((row) => row.maxOut.length)),
				thinking: Math.max(headers.thinking.length, ...rows.map((row) => row.thinking.length)),
				images: Math.max(headers.images.length, ...rows.map((row) => row.images.length)),
			};
			const line = (row: typeof headers) =>
				[
					row.provider.padEnd(widths.provider),
					row.model.padEnd(widths.model),
					row.context.padEnd(widths.context),
					row.maxOut.padEnd(widths.maxOut),
					row.thinking.padEnd(widths.thinking),
					row.images.padEnd(widths.images),
				].join("  ");
			const text = [line(headers), ...rows.map((row) => line(row))].join("\n");
			return {
				content: [{ type: "text", text }],
				details: { count: rows.length, search: search || undefined },
			};
		},
	});
}
