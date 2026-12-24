# 0055. Allow time for a recording to upload

- Date: 2026-12-24
- Status: Accepted

## Context

A recording in the second request of [ADR 0053](0053-the-gateway-decides-when-to-look.md) can be several megabytes. The server must read it before it can send any headers. Apple documents the [request timeout](https://developer.apple.com/documentation/foundation/urlsessionconfiguration/timeoutintervalforrequest) in terms of data arriving. We cannot rely on bytes sent resetting it.

## Decision

We will give a turn carrying recording bytes a URL request timeout of 180 seconds. A question or a camera failure still gets 20 seconds as in [ADR 0026](0026-gateway-stream-failure-rules.md). The gateway accepts up to 16 MB of base64, which takes about 128 seconds at 1 Mbit/s.

## Consequences

A mobile upload can take longer than 20 seconds. A stalled response to a recording can also take longer to fail. Very slow links can still time out. A separate upload and polling endpoint would require changing the gateway protocol.
