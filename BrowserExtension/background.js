import { startBridge } from "./bridge.mjs";

startBridge(globalThis.browser ?? globalThis.chrome);
