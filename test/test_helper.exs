Code.require_file("support/fixtures.exs", __DIR__)
Code.require_file("support/byte_diff.exs", __DIR__)
Code.require_file("support/manifest_source.exs", __DIR__)
Code.require_file("support/decode_perf.exs", __DIR__)

ExUnit.start(exclude: [:slow])
