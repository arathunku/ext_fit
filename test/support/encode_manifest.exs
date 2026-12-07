# Which payloads `ExtFit.Encode.encode/2` with `field_bytes: :ignore` cannot reproduce from the
# decoded `:raw_value`, per fixture and reason, pinned by test/ext_fit/encode_strict_test.exs.
#
#   * `:unknown_field` - a developer field no field_description declared: it has no `:raw_value`,
#     so it is written as the invalid sentinel.
#   * `:string_tail` - a string field with bytes other than NUL after its first NUL: the decoder
#     reads a string up to the first NUL.
#
# Any new, changed or vanished entry fails the test. Regenerate with
#
#     EXT_FIT_REGEN_MANIFEST=1 mix test test/ext_fit/encode_strict_test.exs
#
# and review the diff of this file.
%{
  "20170518-191602-1740899583.fit" => %{string_tail: 1},
  "Settings.fit" => %{string_tail: 3},
  "garmin-edge-820-bike.fit" => %{string_tail: 1},
  "garmin-fenix-5-bike.fit" => %{string_tail: 1, unknown_field: 1},
  "garmin-fenix-5-run.fit" => %{string_tail: 1, unknown_field: 1},
  "garmin-fenix-5-walk.fit" => %{string_tail: 1, unknown_field: 1},
  "garmin-fr935-cr.fit" => %{string_tail: 1}
}
