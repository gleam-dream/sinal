# Sinal usage examples

Compiled, runnable public API examples. Each module under `src/usage/` covers one topic with a `run` function that checks its behavior. Breaking an example fails the gate.

Run from this directory:

```sh
nix develop ../.. --command gleam run   # run every example once
nix develop ../.. --command gleam test  # run each as a test
```

The gate profiles in [AGENTS.md](../../AGENTS.md) run the examples after the package tests.
