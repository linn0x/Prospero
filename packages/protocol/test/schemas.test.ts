import { describe, expect, it } from "vitest";
import {
  PairingPayloadSchema,
  ProtocolError,
  deriveRelayRouteId,
  generateKeyPairB64,
  parseC2S,
  parseS2C,
} from "../src/index.js";

describe("message schemas", () => {
  it("preserves optional framing and terminal capabilities without enabling them for legacy clients", () => {
    const clientInfo = { platform: "ios", appVersion: "test" };
    const hello = { type: "hello", token: "0123456789abcdef", clientPubKey: generateKeyPairB64().publicKey, clientInfo };
    expect(parseC2S(hello)).toEqual(hello);
    const current = { ...hello, clientInfo: { ...clientInfo, binaryBox: true, terminalUtf8: true, boxLanes: true } };
    expect(parseC2S(current)).toEqual(current);
    for (const type of ["connection.park", "connection.resume"]) {
      expect(parseC2S({ type })).toEqual({ type });
    }
    expect(parseS2C({ type: "connection.parked" })).toEqual({ type: "connection.parked" });
    const barrier = { type: "connection.pong", id: "test", bulkThrough: 13 };
    expect(parseS2C(barrier)).toEqual(barrier);
    expect(() => parseS2C({ ...barrier, bulkThrough: -1 })).toThrow();
    const ack = { type: "term.ack", sid: "s", seq: 5, bulkThrough: 4 };
    expect(parseC2S(ack)).toEqual(ack);
    const attach = { type: "session.attach", sid: "s", lastSeq: 5, compact: true, preferSnapshot: true, resume: true };
    expect(parseC2S(attach)).toEqual(attach);
    const output = { type: "term.output", sid: "s", seq: 6, baseSeq: 5, dataB64: "", ansi: "\u001b[31m你好\r\n" };
    expect(parseS2C(output)).toEqual(output);
  });

  it("接受合法 C2S", () => {
    expect(
      parseC2S({ type: "session.create", agent: "shell", cols: 80, rows: 24 }),
    ).toMatchObject({ agent: "shell" });
    expect(
      parseC2S({ type: "session.create", agent: "deepseek", cols: 80, rows: 24 }),
    ).toMatchObject({ agent: "deepseek" });
    expect(
      parseC2S({
        type: "session.create",
        agent: "codex",
        kind: "structured",
        resume: { id: "thread-1", fork: true },
        cols: 80,
        rows: 24,
      }),
    ).toMatchObject({ resume: { id: "thread-1", fork: true } });
    expect(
      parseC2S({ type: "session.attach", sid: "abc", lastSeq: 42 }),
    ).toMatchObject({ lastSeq: 42 });
    expect(parseC2S({ type: "connection.ping", id: "ping-1" })).toEqual({
      type: "connection.ping",
      id: "ping-1",
    });
    expect(parseC2S({ type: "workspace.list", path: "Projects/prospero" })).toMatchObject({
      path: "Projects/prospero",
    });
    expect(parseC2S({
      type: "workspace.list",
      root: "D:",
      path: "Projects",
      mkdir: "New project",
    })).toMatchObject({ root: "D:", mkdir: "New project" });
    expect(
      parseC2S({
        type: "chat.attachment.get",
        sid: "s",
        msgId: "u1",
        attachmentId: "image-1.png",
        offset: 0,
        length: 1024,
        requestId: "r1",
      }),
    ).toMatchObject({ type: "chat.attachment.get", attachmentId: "image-1.png" });
  });

  it("拒绝为非 Codex 会话请求 fork", () => {
    expect(() =>
      parseC2S({
        type: "session.create",
        agent: "claude",
        kind: "structured",
        resume: { id: "session-1", fork: true },
        cols: 80,
        rows: 24,
      }),
    ).toThrow("resume.fork only supports Codex");
  });

  it("拒绝未知类型与缺字段", () => {
    expect(() => parseC2S({ type: "hack.the.planet" })).toThrowError(ProtocolError);
    expect(() => parseC2S({ type: "term.input", sid: "s" })).toThrowError(
      ProtocolError,
    ); // 缺 dataB64
    expect(() => parseC2S({ type: "term.input", sid: "s", dataB64: "" })).toThrowError(
      ProtocolError,
    );
    expect(() => parseC2S({ type: "workspace.list", path: "../secret" })).toThrowError(
      ProtocolError,
    );
    expect(() => parseC2S({ type: "workspace.list", path: "/tmp" })).toThrowError(
      ProtocolError,
    );
    expect(() => parseC2S({
      type: "workspace.list",
      root: "D:",
      path: "Projects",
      mkdir: "bad/name",
    })).toThrowError(ProtocolError);
  });

  it("接受合法 S2C 并拒绝坏值", () => {
    expect(
      parseS2C({
        type: "hello.ok",
        host: { name: "mac", daemonVersion: "0.0.1", protocolVersion: 0 },
        sessions: [],
      }),
    ).toMatchObject({ type: "hello.ok" });
    expect(() =>
      parseS2C({ type: "term.output", sid: "s", dataB64: "aGk=", seq: -1 }),
    ).toThrowError(ProtocolError);
    expect(
      parseS2C({
        type: "workspace.listing",
        root: "D:",
        path: "Projects",
        cwd: "D:\\Projects",
        entries: [{ name: "Prospero", kind: "dir", size: 0, mtime: 1 }],
      }),
    ).toMatchObject({ type: "workspace.listing", root: "D:", cwd: "D:\\Projects" });
    expect(parseS2C({ type: "connection.pong", id: "ping-1" })).toEqual({
      type: "connection.pong",
      id: "ping-1",
    });
    expect(
      parseS2C({
        type: "chat.attachment.chunk",
        sid: "s",
        msgId: "u1",
        attachmentId: "image-1.png",
        mimeType: "image/png",
        dataB64: "aGk=",
        total: 2,
        eof: true,
        requestId: "r1",
      }),
    ).toMatchObject({ type: "chat.attachment.chunk", eof: true });
  });

  it("PairingPayload 校验端口与公钥长度", () => {
    const good = {
      v: 0,
      name: "mac",
      addrs: ["1.2.3.4"],
      port: 7423,
      token: "0123456789abcdef",
      pubKey: generateKeyPairB64().publicKey,
    };
    expect(PairingPayloadSchema.safeParse(good).success).toBe(true);
    expect(PairingPayloadSchema.safeParse({ ...good, port: 70000 }).success).toBe(
      false,
    );
    expect(PairingPayloadSchema.safeParse({ ...good, pubKey: "aGk=" }).success).toBe(
      false,
    );
    expect(PairingPayloadSchema.safeParse({ ...good, addrs: [] }).success).toBe(
      false,
    );
    expect(
      PairingPayloadSchema.safeParse({
        ...good,
        addrs: [],
        relay: {
          v: 1,
          url: "wss://relay.example.com/v1",
          routeId: deriveRelayRouteId("BwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwc"),
          deviceId: "device_0123456789",
          token: "ticket_0123456789",
        },
      }).success,
    ).toBe(true);
  });
});
