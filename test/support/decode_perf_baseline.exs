# What decoding a few fixtures costs, pinned by test/ext_fit/decode_perf_test.exs: `:reductions`
# (CPU), `:allocated_words` and `:peak_heap_words` (memory), measured as
# ExtFit.DecodePerf.measure/1 documents, on the OTP release and Elixir version below.
#
# `mix test` fails when a metric is more than 10% (allocation) or 15% (peak heap) above these
# numbers (and by more than 4000 words), or more than 20% below them. Reductions
# are recorded and printed but not gated: they moved by up to 9% between runs. The comparison is
# skipped on other versions.
# Regenerate on purpose, after a change that is meant to move them, with
#
#     EXT_FIT_REGEN_PERF_BASELINE=1 mix test test/ext_fit/decode_perf_test.exs
#
# and review the diff of this file.
%{
  versions: %{otp: "28", elixir: "1.20"},
  fixtures: %{
    "2023-06-04-garmin-955-running.fit" => %{
      reductions: 13_456_077,
      allocated_words: 16_164_492,
      peak_heap_words: 3_777_845
    },
    "Activity.fit" => %{reductions: 96_487, allocated_words: 100_917, peak_heap_words: 5882},
    "activity-large-fenxi2-multisport.fit" => %{
      reductions: 77_903_892,
      allocated_words: 81_117_791,
      peak_heap_words: 11_783_588
    },
    "avg-speed.fit" => %{reductions: 48_587_859, allocated_words: 52_641_311, peak_heap_words: 7_541_323},
    "compressed-speed-distance.fit" => %{reductions: 2_446_553, allocated_words: 2_428_835, peak_heap_words: 160_150}
  }
}
