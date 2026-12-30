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
  versions: %{otp: "29", elixir: "1.20"},
  fixtures: %{
    "2023-06-04-garmin-955-running.fit" => %{
      reductions: 12_791_712,
      allocated_words: 17_174_966,
      peak_heap_words: 2_202_786
    },
    "Activity.fit" => %{reductions: 22_403, allocated_words: 30_160, peak_heap_words: 4593},
    "activity-large-fenxi2-multisport.fit" => %{
      reductions: 35_359_961,
      allocated_words: 46_155_488,
      peak_heap_words: 5_602_527
    },
    "avg-speed.fit" => %{reductions: 24_306_381, allocated_words: 33_163_388, peak_heap_words: 4_421_378},
    "compressed-speed-distance.fit" => %{reductions: 475_219, allocated_words: 685_548, peak_heap_words: 137_417}
  }
}
