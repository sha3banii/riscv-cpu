// A dense (fully-connected) layer's inner loop is exactly this: each
// output neuron is a dot product of the input vector against one row
// of weights. This is the actual shape of MLPerf Tiny's Anomaly
// Detection autoencoder (four 128-unit FC layers) -- the benchmark
// workload decided in docs/design-notes.md.
int dot_product(const int *a, const int *b, int n) {
  int sum = 0;
  for (int i = 0; i < n; i++) {
    sum += a[i] * b[i];
  }
  return sum;
}
