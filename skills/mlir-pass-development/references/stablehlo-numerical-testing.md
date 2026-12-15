# Numerical validation of StableHLO lowerings

When the optimizer will not fold a generated helper (private function, `stablehlo.while`, etc.), execute the lowered module instead of asserting on optimizer output.

## Recipe

```sh
enzymexlamlir-opt --lower-<pass> --chlo-legalize-to-stablehlo input.mlir > lowered.mlir
stablehlo-translate --interpret lowered.mlir
```

- `--chlo-legalize-to-stablehlo` is required if the lowering emits CHLO ops (`chlo.lgamma`, etc.); otherwise the interpreter reports `Dialect 'chlo' not found for custom op`.
- Use a no-argument `@main` that feeds `stablehlo.constant` values through the op and returns the result(s). The interpreter prints one value per line.
- Compare the printed values against a trusted reference (e.g. SciPy) offline, then bake the expected values into the lit test.

## Lit test shape

```mlir
// RUN: enzymexlamlir-opt --lower-<pass> --chlo-legalize-to-stablehlo %s | stablehlo-translate --interpret | FileCheck %s

// CHECK-DAG: tensor<f64> {6.671318618245
// CHECK-DAG: tensor<f64> {6.679372061847

func.func @main() -> (tensor<f64>, tensor<f64>) {
  // constants -> op -> return
}
```

- Use `CHECK-DAG` for multiple results; output order is not guaranteed to match source order.
- Match a stable prefix of the printed value, not the last digits. Formatting varies: exponents may print as `E-204` or `e-204`, and infinities may print as `0x7FF0000000000000`.
- Put edge cases in the same module: negative/non-integral parameters, large order, large argument, negative argument, zero, and mixed f32/f64 ops.
- Keep structural checks in a separate RUN line/FileCheck prefix so a numerical failure is distinguishable from a structural one.