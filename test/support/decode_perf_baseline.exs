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
      reductions: 14_063_987,
      allocated_words: 17_645_940,
      peak_heap_words: 2_108_362
    },
    "Activity.fit" => %{reductions: 34_158, allocated_words: 37_813, peak_heap_words: 4442},
    "activity-large-fenxi2-multisport.fit" => %{
      reductions: 54_826_695,
      allocated_words: 58_733_736,
      peak_heap_words: 5_607_476
    },
    "avg-speed.fit" => %{reductions: 34_776_341, allocated_words: 39_328_811, peak_heap_words: 4_452_342},
    "compressed-speed-distance.fit" => %{reductions: 1_137_927, allocated_words: 1_168_241, peak_heap_words: 142_553}
  }
}
