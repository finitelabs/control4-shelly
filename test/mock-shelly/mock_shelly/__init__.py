"""Software Shelly devices for the driver's tests.

Gen2+ devices answer JSON-RPC over HTTP and a WebSocket on /rpc, with SHA-256 digest auth,
NotifyStatus, NotifyEvent and NotifyFullStatus, profiles and webhooks. Gen1 devices answer
/shelly, /status and /settings. Everything is modeled on Shelly's public API docs,
https://shelly-api-docs.shelly.cloud/.
"""
