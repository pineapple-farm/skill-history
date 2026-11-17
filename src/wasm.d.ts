// Wrangler bundles .wasm imports as compiled WebAssembly.Module instances.
declare module "*.wasm" {
  const module: WebAssembly.Module;
  export default module;
}
