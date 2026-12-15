// Log of every car command, kept in the BydServer Durable Object's SQLite next to the trip log.
//
// Cloud commands are recorded by the Durable Object as it passes POST /command/{name} to the
// container: who sent it (the app's X-Command-Source and X-Phone-* headers, the caller's IP and
// user agent), then what the container answered. A request without X-Command-Source comes from
// something other than this app. Bluetooth commands never reach the server, so the app reports
// them afterwards through POST /commands/log.

const RETENTION_DAYS = 90;
const SOURCES = new Set(["app", "widget", "handoff", "notification", "autolock", "autounlock"]);

const SCHEMA = `
  CREATE TABLE IF NOT EXISTS commands (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    command_id TEXT,
    at TEXT NOT NULL,
    command TEXT NOT NULL,
    channel TEXT NOT NULL,
    source TEXT NOT NULL,
    phone_id TEXT,
    phone_name TEXT,
    ip TEXT,
    user_agent TEXT,
    wait INTEGER,
    status INTEGER,
    result TEXT,
    detail TEXT,
    finished_at TEXT
  );
  CREATE INDEX IF NOT EXISTS commands_at ON commands(at);
  CREATE INDEX IF NOT EXISTS commands_command_id ON commands(command_id)
`;

function headerText(value, max = 200) {
  if (!value) return null;
  let text = value;
  try {
    text = decodeURIComponent(value);
  } catch {
    // Not percent-encoded: keep it as sent.
  }
  return text.slice(0, max);
}

export function commandSource(value) {
  const source = (value ?? "").trim().toLowerCase();
  return SOURCES.has(source) ? source : source ? `other:${source.slice(0, 40)}` : "unknown";
}

// What the container's answer says happened to the command.
export function commandResult(status, body) {
  if (status >= 200 && status < 300) {
    if (body?.accepted === true) return "accepted";
    if (body?.success === true) return "confirmed";
    if (body?.success === false) return "not_confirmed";
    return "ok";
  }
  if (status === 404) return "unknown_command";
  return "failed";
}

export class CommandLog {
  constructor(sql, { now = () => new Date() } = {}) {
    this.sql = sql;
    this.now = now;
    for (const statement of SCHEMA.split(";")) {
      if (statement.trim()) sql.exec(statement);
    }
  }

  seen(commandId) {
    return commandId != null && this.sql.exec(`SELECT 1 FROM commands WHERE command_id = ?`, commandId).toArray().length > 0;
  }

  // Records a cloud command as it arrives; returns the row id for finish(). A request that
  // repeats an earlier one's X-Command-Id (a client retry) gets a row of its own, marked so.
  start(request, name) {
    const url = new URL(request.url);
    const headers = request.headers;
    const wait = url.searchParams.get("wait");
    const commandId = headerText(headers.get("X-Command-Id"), 64);
    const repeat = this.seen(commandId);
    const rows = this.sql
      .exec(
        `INSERT INTO commands (command_id, at, command, channel, source, phone_id, phone_name, ip, user_agent, wait, detail)
         VALUES (?, ?, ?, 'cloud', ?, ?, ?, ?, ?, ?, ?)
         RETURNING id`,
        commandId,
        this.now().toISOString(),
        name.slice(0, 40),
        commandSource(headers.get("X-Command-Source")),
        headerText(headers.get("X-Phone-Id"), 64),
        headerText(headers.get("X-Phone-Name"), 80),
        headers.get("CF-Connecting-IP"),
        headerText(headers.get("User-Agent")),
        wait === "false" ? 0 : 1,
        repeat ? "repeat of an earlier request" : null,
      )
      .toArray();
    return rows[0]?.id ?? null;
  }

  finish(id, { status, result, detail = null }) {
    if (id == null) return;
    this.sql.exec(
      `UPDATE commands SET status = ?, result = ?, detail = COALESCE(?, detail), finished_at = ? WHERE id = ?`,
      status,
      result,
      detail == null ? null : String(detail).slice(0, 300),
      this.now().toISOString(),
      id,
    );
  }

  // Bluetooth commands the app sent straight to the car. Each carries its own id, so a report
  // the app sends again after a failed upload is stored once.
  report({ phoneId, phoneName, entries = [] }) {
    let stored = 0;
    for (const entry of Array.isArray(entries) ? entries : []) {
      if (!entry?.id || !entry.command || !entry.at || Number.isNaN(Date.parse(entry.at))) continue;
      if (this.seen(String(entry.id).slice(0, 64))) continue;
      const rows = this.sql
        .exec(
          `INSERT INTO commands (command_id, at, command, channel, source, phone_id, phone_name, result, detail, finished_at)
           VALUES (?, ?, ?, 'bluetooth', ?, ?, ?, ?, ?, ?) RETURNING id`,
          String(entry.id).slice(0, 64),
          new Date(entry.at).toISOString(),
          String(entry.command).slice(0, 40),
          commandSource(entry.source),
          phoneId ? String(phoneId).slice(0, 64) : null,
          phoneName ? String(phoneName).slice(0, 80) : null,
          entry.result ? String(entry.result).slice(0, 40) : null,
          entry.detail ? String(entry.detail).slice(0, 300) : null,
          this.now().toISOString(),
        )
        .toArray();
      stored += rows.length;
    }
    return { stored };
  }

  list({ limit = 100 } = {}) {
    const rows = this.sql.exec(`SELECT * FROM commands ORDER BY at DESC, id DESC LIMIT ?`, limit).toArray();
    return {
      commands: rows.map((r) => ({
        id: r.command_id ?? String(r.id),
        at: r.at,
        command: r.command,
        channel: r.channel,
        source: r.source,
        phoneId: r.phone_id,
        phoneName: r.phone_name,
        ip: r.ip,
        userAgent: r.user_agent,
        wait: r.wait == null ? null : r.wait === 1,
        status: r.status,
        result: r.result,
        detail: r.detail,
        finishedAt: r.finished_at,
      })),
    };
  }

  prune() {
    const horizon = new Date(this.now().getTime() - RETENTION_DAYS * 86400000).toISOString();
    this.sql.exec(`DELETE FROM commands WHERE at < ?`, horizon);
  }
}
