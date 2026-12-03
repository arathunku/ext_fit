# Which payloads `ExtFit.Encode.encode/2` with `field_bytes: :ignore` cannot reproduce from the
# decoded `:raw_value`, per fixture and reason, pinned by test/ext_fit/encode_strict_test.exs.
#
#   * `:unknown_field` - a field the profile does not know: it has no `:raw_value`, so it is
#     written as the invalid sentinel.
#   * `:string_tail` - a string field with bytes other than NUL after its first NUL: the decoder
#     reads a string up to the first NUL.
#
# Any new, changed or vanished entry fails the test. Regenerate with
#
#     EXT_FIT_REGEN_MANIFEST=1 mix test test/ext_fit/encode_strict_test.exs
#
# and review the diff of this file.
%{
  "2013-02-06-12-11-14.fit" => %{unknown_field: 175},
  "2015-10-13-08-43-15.fit" => %{unknown_field: 7},
  "20170518-191602-1740899583.fit" => %{string_tail: 1, unknown_field: 1738},
  "2023-06-04-garmin-955-running.fit" => %{unknown_field: 44_094},
  "Edge810-Vector-2013-08-16-15-35-10.fit" => %{unknown_field: 190},
  "Settings.fit" => %{string_tail: 3, unknown_field: 33},
  "Settings2.fit" => %{unknown_field: 33},
  "antfs-dump.63.fit" => %{unknown_field: 6},
  "avg-speed.fit" => %{unknown_field: 96_463},
  "compressed-speed-distance.fit" => %{unknown_field: 19},
  "event_timestamp.fit" => %{unknown_field: 219},
  "garmin-edge-500-activity.fit" => %{unknown_field: 718},
  "garmin-edge-820-bike.fit" => %{string_tail: 1, unknown_field: 182},
  "garmin-fenix-5-bike.fit" => %{string_tail: 1, unknown_field: 270},
  "garmin-fenix-5-run.fit" => %{string_tail: 1, unknown_field: 195},
  "garmin-fenix-5-walk.fit" => %{string_tail: 1, unknown_field: 189},
  "garmin-fr935-cr.fit" => %{string_tail: 1, unknown_field: 10_636},
  "invalid/elemnt-bolt-no-application-id-inside-developer-data-id.fit" => %{unknown_field: 89},
  "sample-activity-indoor-trainer.fit" => %{unknown_field: 55},
  "sample-activity.fit" => %{unknown_field: 355}
}
