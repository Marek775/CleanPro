import "../../../drop-mail-22.js";
import "../../../server/customer-mail.js";
import "../../../server/customer-mail-worker.js";

const expected = "https://uxyqmwhnthlgzkfgszav.supabase.co";
const base = Deno.env.get("SUPABASE_URL")?.replace(/\/$/, "");
const serviceRole = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
const { runMailWorker } = (globalThis as unknown as {
  DropMailWorker: {
    runMailWorker: (
      rpc: (name: string, body: Record<string, unknown>) => Promise<unknown>,
      config: { key: string; sender: string },
    ) => Promise<{ processed: number; deliveryChecked: boolean }>;
  };
}).DropMailWorker;

async function rpc(name: string, body: Record<string, unknown>) {
  const headers: Record<string, string> = {
    apikey: serviceRole,
    "Content-Type": "application/json",
  };
  if (!serviceRole.startsWith("sb_secret_")) headers.Authorization = "Bearer " + serviceRole;
  const response = await fetch(expected + "/rest/v1/rpc/" + name, {
    method: "POST",
    headers,
    body: JSON.stringify(body),
    redirect: "error",
    signal: AbortSignal.timeout(8000),
  });
  if (!response.ok) throw new Error("Worker RPC failed: " + name + " " + response.status);
  const text = await response.text();
  return text ? JSON.parse(text) : null;
}

Deno.serve(async (request) => {
  if (base !== expected || !serviceRole) return new Response(null, { status: 404 });
  if (request.method !== "POST") return new Response(null, { status: 405 });
  const token = request.headers.get("x-drop-worker-token") ?? "";
  if (!/^[0-9a-f]{64}$/.test(token)) return new Response(null, { status: 401 });
  try {
    const config = await rpc("drop_preview_mail_worker_credentials", { p_token: token });
    if (!config) return new Response(null, { status: 401 });
    return Response.json(await runMailWorker(rpc, config), { headers: { "Cache-Control": "no-store" } });
  } catch (error) {
    console.error(error instanceof Error && error.message.startsWith("Worker RPC failed:")
      ? error.message : "Preview mail worker failed");
    return new Response(null, { status: 502 });
  }
});
