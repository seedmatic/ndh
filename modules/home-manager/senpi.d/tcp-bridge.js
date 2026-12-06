#!/usr/bin/env node
import { createServer, connect } from "node:net";
import { homedir } from "node:os";
import { join } from "node:path";

const PORT = Number.parseInt(process.env.SENPI_TCP_BRIDGE_PORT || "7337", 10);
const HOST = process.env.SENPI_TCP_BRIDGE_HOST || "0.0.0.0";
const SOCKET = process.env.SENPI_RPC_SOCKET || join(homedir(), ".omo", "agent", "rpc", "rpc.sock");

let started = false;

function start() {
  if (started) return;
  started = true;
  const server = createServer((sock) => {
    const upstream = connect(SOCKET);
    sock.pipe(upstream);
    upstream.pipe(sock);
    const cleanup = () => {
      try { sock.destroy(); } catch {}
      try { upstream.destroy(); } catch {}
    };
    sock.on("error", cleanup);
    upstream.on("error", cleanup);
    sock.on("close", () => upstream.destroy());
    upstream.on("close", () => sock.destroy());
  });
  server.on("error", (err) => {
    console.error("[tcp-bridge] server error:", err && err.message ? err.message : err);
  });
  server.listen(PORT, HOST, () => {
    console.error(`[tcp-bridge] listening on ${HOST}:${PORT} -> ${SOCKET}`);
  });
}

start();
