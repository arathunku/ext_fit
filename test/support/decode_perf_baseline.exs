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
      reductions: 14_062_563,
      allocated_words: 17_645_940,
      peak_heap_words: 2_108_362
    },
    "Activity.fit" => %{reductions: 24_421, allocated_words: 30_837, peak_heap_words: 4437},
    "activity-large-fenxi2-multisport.fit" => %{
      reductions: 39_706_668,
      allocated_words: 48_166_800,
      peak_heap_words: 5_548_311
    },
    "avg-speed.fit" => %{reductions: 26_456_712, allocated_words: 33_478_127, peak_heap_words: 4_289_942},
    "compressed-speed-distance.fit" => %{reductions: 543_208, allocated_words: 736_245, peak_heap_words: 145_598}
  }
}
