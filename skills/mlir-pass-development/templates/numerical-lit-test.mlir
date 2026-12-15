// RUN: enzymexlamlir-opt --lower-PASS --chlo-legalize-to-stablehlo %s | stablehlo-translate --interpret | FileCheck %s

// Replace PASS, the op, inputs, and expected prefixes with values verified
// against a trusted reference. Use CHECK-DAG for multiple results.
// CHECK-DAG: tensor<f64> {EXPECTED_PREFIX

func.func @main() -> tensor<f64> {
  %arg = stablehlo.constant dense<INPUT> : tensor<f64>
  %out = "dialect.op"(%arg) : (tensor<f64>) -> tensor<f64>
  return %out : tensor<f64>
}