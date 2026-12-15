import { Container, getContainer } from "@cloudflare/containers";
import { CommandLog, commandResult } from "./commands.js";
import { TripStore } from "./trips.js";

// Settings the container gets from the Worker's vars and secrets (see wrangler.jsonc).
const SETTINGS = [
  "APP_TOKEN",
  "BYD_USERNAME",
  "BYD_PASSWORD",
  "BYD_CONTROL_PIN",
  "BYD_BASE_URL",
  "BYD_COUNTRY_CODE",
  "BYD_LANGUAGE",
  "BYD_TIME_ZONE",
  "BYD_SKIP_COMMAND_GATE",
  "BYD_POLL_MINUTES",
  "BLE_KEY_JSON",
];

// One container runs server.py for a long time: it holds the BYD login and the MQTT
// connection that feeds its cache. The cron trigger below keeps it from idling out.
//
// The same Durable Object also owns the trip log: its SQLite holds the snapshots pulled from
// the container, the trips derived from them, the phones' events, settings and the car lease,
// and the log of every command sent to the car (commands.js).
export class BydServer extends Container {
  defaultPort = 8080;
  sleepAfter = "1h";

  constructor(ctx, env) {
    super(ctx, env);
    this.envVars = Object.fromEntries(SETTINGS.filter((k) => env[k] !== undefined).map((k) => [k, env[k]]));
    this.trips = new TripStore(ctx.storage.sql);
    this.commands = new CommandLog(ctx.storage.sql);
  }

  async fetch(request) {
    const url = new URL(request.url);
    const path = url.pathname.replace(/\/+$/, "");
    if (path === "/trips/sync" && request.method === "POST") {
      this.commands.prune();
      return Response.json(await this.syncTrips());
    }
    const command = path.match(/^\/command\/([^/]+)$/);
    if (command && request.method === "POST") {
      return this.forwardCommand(request, command[1]);
    }
    if (path === "/commands" && request.method === "GET") {
      const limit = Math.min(Math.max(Number(url.searchParams.get("limit")) || 100, 1), 500);
      return Response.json(this.commands.list({ limit }));
    }
    if (path === "/commands/log" && request.method === "POST") {
      let body;
      try {
        body = await request.json();
      } catch {
        return Response.json({ detail: "Bad JSON body" }, { status: 400 });
      }
      return Response.json(this.commands.report(body ?? {}));
    }
    const handled = await this.trips.handle(request);
    return handled ?? super.fetch(request);
  }

  // Records the command, passes it to the container, then records what the container answered.
  async forwardCommand(request, name) {
    const id = this.commands.start(request, name);
    let response;
    try {
      response = await super.fetch(request);
    } catch (error) {
      this.commands.finish(id, { status: 0, result: "failed", detail: String(error) });
      throw error;
    }
    const body = await response
      .clone()
      .json()
      .catch(() => null);
    this.commands.finish(id, {
      status: response.status,
      result: commandResult(response.status, body),
      detail: response.ok ? null : body?.detail,
    });
    return response;
  }

  // Pulls new snapshots, prices and (hourly) energy figures from the container into SQLite.
  async syncTrips() {
    // The container checks the same bearer token as the public Worker, so the sync must send it.
    const headers = { Authorization: `Bearer ${this.envVars.APP_TOKEN ?? ""}` };
    const fetchJson = async (path) => {
      try {
        const response = await super.fetch(new Request(`http://container${path}`, { headers }));
        if (!response.ok) return null;
        return await response.json();
      } catch (error) {
        console.log("trip sync", path, String(error));
        return null;
      }
    };
    return this.trips.sync(fetchJson);
  }
}

export default {
  async fetch(request, env) {
    // Reject unauthenticated requests here so they never reach the container.
    if (!env.APP_TOKEN) {
      return Response.json({ detail: "Server not configured" }, { status: 503 });
    }
    if (request.headers.get("Authorization") !== `Bearer ${env.APP_TOKEN}`) {
      return Response.json({ detail: "Bad or missing token" }, { status: 401 });
    }
    return getContainer(env.BYD_SERVER).fetch(request);
  },

  // Keeps the container awake (and starts it after a deploy or an eviction), then pulls the
  // car's latest snapshots and prices into the trip log.
  async scheduled(_event, env) {
    const container = getContainer(env.BYD_SERVER);
    const response = await container.fetch(new Request("http://container/health"));
    console.log("keepalive", response.status, await response.text());
    const sync = await container.fetch(new Request("http://container/trips/sync", { method: "POST" }));
    console.log("trip sync", sync.status, await sync.text());
  },
};
