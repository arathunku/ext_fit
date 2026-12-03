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
      reductions: 14_467_467,
      allocated_words: 18_092_817,
      peak_heap_words: 2_204_554
    },
    "Activity.fit" => %{reductions: 100_782, allocated_words: 104_558, peak_heap_words: 5468},
    "activity-large-fenxi2-multisport.fit" => %{
      reductions: 79_427_658,
      allocated_words: 84_152_666,
      peak_heap_words: 5_865_599
    },
    "avg-speed.fit" => %{reductions: 50_319_436, allocated_words: 55_183_539, peak_heap_words: 4_393_753},
    "compressed-speed-distance.fit" => %{reductions: 2_481_596, allocated_words: 2_505_121, peak_heap_words: 145_658}
  }
}
