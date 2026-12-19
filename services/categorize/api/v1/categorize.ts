// Vercel Function: POST /api/v1/categorize (rewritten from /v1/categorize in vercel.json).
import { createApp } from "../../src/app.js";

const handle = createApp();

export function POST(request: Request): Promise<Response> {
  return handle(request);
}

export function GET(request: Request): Promise<Response> {
  return handle(request); // answers 405
}
