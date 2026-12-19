import Anthropic from "@anthropic-ai/sdk";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import type { MessagesClient } from "../src/classify.js";

export const wireExample = JSON.parse(
  readFileSync(fileURLToPath(new URL("../contract/wire-example.json", import.meta.url)), "utf8"),
) as {
  path: string;
  limits: { maxPayees: number; maxPayeeLength: number };
  vocabulary: string[];
  request: { payees: string[] };
  response: { results: { payee: string; categoryKey: string | null; confidence: number; source: string }[] };
};

type Reply = Anthropic.Message | Error | ((params: Anthropic.MessageCreateParamsNonStreaming) => Anthropic.Message);

/** A scripted stand-in for `client.messages.create`. No network. */
export class FakeClient implements MessagesClient {
  readonly calls: Anthropic.MessageCreateParamsNonStreaming[] = [];
  private readonly replies: Reply[];

  constructor(replies: Reply[]) {
    this.replies = [...replies];
  }

  messages = {
    create: async (params: Anthropic.MessageCreateParamsNonStreaming): Promise<Anthropic.Message> => {
      this.calls.push(structuredClone(params));
      const next = this.replies.shift();
      if (!next) throw new Error("FakeClient: unexpected call");
      if (next instanceof Error) throw next;
      return typeof next === "function" ? next(params) : next;
    },
  };
}

export function message(
  content: unknown[],
  stop_reason: Anthropic.StopReason = "end_turn",
): Anthropic.Message {
  return {
    id: "msg_test",
    type: "message",
    role: "assistant",
    model: "claude-haiku-5-5",
    content,
    stop_reason,
    stop_sequence: null,
    usage: { input_tokens: 10, output_tokens: 10 },
  } as unknown as Anthropic.Message;
}

/** A structured-output reply: `{results: [...]}` as the text block. */
export function modelReply(results: { id: number; categoryKey: string; confidence: number }[]): Anthropic.Message {
  return message([{ type: "text", text: JSON.stringify({ results }) }]);
}

/** A search-step reply ending in a record_categories tool call. */
export function searchReply(results: { id: number; categoryKey: string; confidence: number }[]): Anthropic.Message {
  return message(
    [
      { type: "server_tool_use", id: "srvtoolu_1", name: "web_search", input: { query: "x" } },
      { type: "web_search_tool_result", tool_use_id: "srvtoolu_1", content: [] },
      { type: "tool_use", id: "toolu_1", name: "record_categories", input: { results } },
    ],
    "tool_use",
  );
}

/** The payees inside a request's <payees> block. */
export function payeesSent(params: Anthropic.MessageCreateParamsNonStreaming): string[] {
  const first = params.messages[0]!;
  const text = typeof first.content === "string" ? first.content : "";
  const m = /<payees>\n([\s\S]*)\n<\/payees>/.exec(text);
  return (JSON.parse(m![1]!) as { id: number; payee: string }[]).map((p) => p.payee);
}

export function apiError(status: number): Error {
  return Anthropic.APIError.generate(status, { type: "error", error: { type: "api_error", message: "x" } }, "x", new Headers());
}

export function post(body: unknown, headers: Record<string, string> = {}): Request {
  return new Request("https://categorize.example.test/v1/categorize", {
    method: "POST",
    headers: { "content-type": "application/json", "x-forwarded-for": "203.0.113.7", ...headers },
    body: typeof body === "string" ? body : JSON.stringify(body),
  });
}
