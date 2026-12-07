# Changelog

<!-- ### Bug fixes -->
<!-- ### Enhancements -->
<!-- ### Backwards incompatible changes -->

## Unreleased

### Enhancements

- A field without a profile definition (an undocumented field, or any field of an unknown message) has its
  `raw_value` decoded by its base type, `value` stays `nil`. Code that used `raw_value == nil` to spot an
  undocumented field now gets its value; an undeclared developer field stays `nil`
- FIT profile updated from 21.126 to 21.222 (new messages such as `training_settings`, `battery`, the
  `hsa_*` Health SDK logging messages and `skin_temp_overnight`, plus new enum values)
- `ExtFit.CRC.crc/1` computes the FIT CRC-16, `ExtFit.CRC.update/2` continues it over further chunks
- `ExtFit.Encode.encode/2` and `encode!/2` write decoded records back to a FIT binary, byte for byte
  (`checksums: :preserve | :recompute`)
- `ExtFit.Encode.encode/2` option `field_bytes: :prefer | :ignore` writes a field from its kept `bytes` (default) or
  always from its `raw_value`, for records whose values were edited
- `ExtFit.Decode.decode/2` option `verify_crc` (default `true`) verifies the header and file CRCs
- `ExtFit.Decode.stream/2` decodes lazily into a stream of the records `decode/2` returns. It raises
  `ExtFit.DecodeError` where `decode/2` returns an error. While `verify_crc` is `true`, it also raises before
  the first record of a file whose header or file CRC does not match or is missing (`verify_crc: false` skips
  that check)
- `ExtFit.Decode.stream/2` also takes an enumerable of binaries, such as `File.stream!(path, 65_536)`, and reads it as
  the stream is consumed. It yields the records of the binary stream, and checks the CRCs as the bytes arrive: a file
  CRC mismatch raises after the file's records, not before its first. The `rest` of an `ExtFit.DecodeError` holds
  the bytes read so far and the source is halted; `drain_on_error: true` reads the source to its end, so `rest`
  equals the binary stream's for the same error, with `verify_crc: false` or a file whose CRCs match (`decode/2`
  raises `ArgumentError` for the option)
- `ExtFit.Decode.stream/2` options `only` (the messages to yield, the others are skipped without being decoded) and
  `framing` (which of `:header`, `:definition` and `:crc` to yield, all by default, none with `only`). A record
  that is yielded equals the one of the unfiltered stream. `decode/2` raises `ArgumentError` for either option
- Decoded records keep the raw bytes an encoder needs to rebuild the file: `bytes` of `FieldData`,
  `base_type_byte` of `FieldDefinition` (the type as written, also when the decoder corrects a misaligned one),
  `extra` of `FitHeader` (header bytes past 14), `time_offset` of `FitData` (compressed timestamp headers) and
  `reserved_bits` of `FitData` and `FitDefinition`
- The result of `ExtFit.Decode.decode/2` takes about half the heap on large files (peak heap and retained result): a
  field equal to the one at its position in the previous data message of the same local message is the same term, so
  the records share it instead of each holding a copy. The decoded values do not change; decoding allocates and runs
  a few percent more, and the sharing is lost when the result is copied to another process or into ETS
- `ExtFit.Decode.decode/2` is up to about 17% faster and allocates up to about 30% less on files with many component
  fields (a large multisport activity; a typical watch file gains little): a component's target field is found by its
  number in a lookup built from the profile instead of a scan of the message's fields. The decoded values do not change
- `ExtFit.Decode.decode/2` is a further 14% faster and allocates 18% less on the same large multisport activity (a
  typical watch file gains little): a component is read as one integer instead of bit by bit. The decoded values do not
  change
- `ExtFit.Decode.decode/2` is a further 6% faster on the same large multisport activity (13% on a file of avg-speed
  components, 7% on one of compressed-speed headers), with 11-14% fewer reductions and 5% less allocation (a typical
  watch file shows no measurable change): the per-definition field list and size are computed once per definition, and
  the hot path does fewer lookups per field. The decoded values do not change

### Bug fixes

- `ExtFit.Decode.decode/2` and `stream/2` no longer raise on corrupted input (`stream/2` of a binary raises
  only `ExtFit.DecodeError`). A string field with invalid UTF-8 bytes dropped the whole decode with a
  `FunctionClauseError`: it now drops the invalid bytes, as the Java SDK does, and keeps the raw bytes in `bytes`. A
  `date_time` or `local_date_time` field whose definition size made it an array raised an `ArithmeticError` in the
  default processor: each element is converted, and a value that is not an integer timestamp is left as it is. A
  `timestamp` field defined as an array raised an `ArithmeticError` at the next compressed timestamp: its last
  integer element anchors it. An `hr` `event_timestamp` too large for a `DateTime` raised an `ArgumentError`: it is left
  as it is
- An expanded component whose value, converted to its target field's raw value, equals the target base type's invalid
  value decodes as invalid (`raw_value` and `value` are `nil`), as the FIT JS and Python SDKs do. Before, an `event`
  `gear_change_data` with `front_gear` bits 0 decoded `front_gear` (a `uint8z`) as 0. Garmin's Java FitCSVTool differs: it
  prints 0 there
- An expanded component has the units of its target field, as FitCSVTool prints them, instead of the component's.
  Before, `record` `enhanced_respiration_rate` was in `"s"`; `raw_bbi` `time`, the `event` `radar_threat_*_approach_speed`
  fields, the `enhanced_avg_respiration_rate` and `enhanced_max_respiration_rate` of `lap`, `session` and `length`, and
  all but the first `hr` `event_timestamp` of an `event_timestamp_12` had no units. Now they are in `"Breaths/min"`,
  `"ms"`, `"m/s"`, `"Breaths/min"` and `"s"` (the default processor still sets the `hr` `event_timestamp` units to
  `nil`, as it turns the value into a `DateTime`)
- A field that resolves to a subfield with components expands the subfield's components, as in the FIT SDK: an `event`
  with `event` `rear_gear_change` or `front_gear_change` decodes `rear_gear_num`, `rear_gear`, `front_gear_num` and
  `front_gear` after `gear_change_data` (and `sport_point` its `score` and `opponent_score`, `radar_threat_alert` its
  four `radar_threat_*` fields); before, only the components of the base field expanded and `gear_change_data` decoded
  as a single integer
- `ExtFit.Decode.decode/2` no longer raises on a field with 0 bytes (a size-0 field definition): it decodes as invalid
  (`raw_value` and `value` are `nil`, `bytes` is `<<>>`); before, a non-array field raised `CaseClauseError`
- A developer field whose size isn't a multiple of its base type's size is read as bytes, as a regular field and the FIT
  SDK do; before, it decoded as invalid or raised
- A `sint8` value decodes as a signed integer (-128 to 127), as `sint16`, `sint32` and `sint64` do: before, `0xFB`
  decoded as 251 instead of -5 (for example a negative `temperature`)
- A developer field definition with no `field_description` (an undeclared developer data index or field number) no
  longer raises: it decodes as an unknown field whose bytes are kept, and a `developer_data_id` or `field_description`
  without a developer data index is skipped, as in the FIT SDK
- Developer fields no longer take part in subfield resolution by field number
- `ExtFit.Processor.DebugProcessor` logs each definition and data record at debug level; before, it logged nothing
- `__chunk__` of a developer-data definition now includes its developer field count byte; before, it was one byte
  short and every later record's `__chunk__.offset` pointed one byte early per developer-data definition before it
- Subfields keep the FIT profile order, so when two subfields match the first one in the profile wins, as in the
  FIT SDK; before, the generated profile listed every field's subfields in reverse
- An empty or all-null string field decodes as invalid (`raw_value` and `value` are `nil`), as in the FIT SDK;
  before, both were `[]`
- A component source field whose array value is entirely invalid no longer expands into component values, as in
  the FIT SDK; before, an all-`0xFF` `compressed_speed_distance` added speed 40.95 and distance 255.94 to the record
- Arrays keep one slot per element, as in the FIT SDK: an invalid element is `nil` in its slot and a byte array
  keeps its `0xFF` bytes; before, invalid elements were dropped and later elements moved up (`bike_profile`
  `front_gear` `<<39, 53, 0, 0>>` decoded as `[39, 53]`)
- A component that has components of its own expands them from its own value, as in the FIT SDK: `record`
  `enhanced_speed` from `compressed_speed_distance` equals `speed`; before, it was read from the
  `compressed_speed_distance` bytes (`speed` 3.55 gave `enhanced_speed` 167.39)
- Components of a big-endian field decode like the same little-endian field, as in the FIT SDK: bytes are swapped
  inside each element only; before, the whole field was reversed and its high zero bytes dropped, so a big-endian
  `raw_bbi` `data` listed its components in reverse with `nil` quality and gap
- A truncated or corrupt header, definition or data message returns `{:error, reason, records, rest}` instead of
  raising, with `rest` starting at the frame that failed: a header shorter than 12 bytes or than its header size,
  a header size below 12 or equal to 13, a type frame other than `.FIT` in a later sub-file, an architecture
  other than 0 and 1, a definition cut inside its field definitions and a data message cut inside its fields
- A body cut before its CRC returns an error instead of raising
- An accumulated component (`record` `distance` from `compressed_speed_distance`, `hr` `event_timestamp` from
  `event_timestamp_12`) continues from the value of its field last read directly, as in the FIT SDK; before, it
  accumulated from 0 (a `distance` of 100.5 m followed by a 12-bit 62.5 m decoded as 62.5 m, now 830.5 m).
  Unlike the SDK, an invalid value or array element (the SDK seeds it as 0) and a field with a float base type
  don't seed.
- `hr` `event_timestamp` times are anchored to the `timestamp` (plus `fractional_timestamp`) of the last `hr`
  message that has one, as in the FIT SDK. Before, an `event_timestamp` expanded from `event_timestamp_12` was
  added to the `timestamp` of the last message of any kind, so it was off by 0 to 3 seconds (the `hr` times of
  `event_timestamp.fit` and `garmin-fr935-cr.fit`), and a directly read `event_timestamp` stayed the seconds
  since device power on (3484594.5 instead of 866295115.5 seconds since the FIT epoch).
  A message with a compressed timestamp header anchors too. Unlike the SDK, an `hr` message before the first
  anchor keeps its `event_timestamp` (offset 0, the SDK raises), an anchor without a valid direct
  `event_timestamp` anchors at 0, an anchor with several `event_timestamp` elements anchors on the first (the
  SDK raises), and the roll-over of an `event_timestamp` below the anchor's is not handled. An `hr`
  `event_timestamp` in a message without `event_timestamp_12` stays a number (seconds since the FIT epoch),
  one with it becomes a `DateTime` through the default processor (unchanged).

### Backwards incompatible changes

- `profile_ver` and `body_size` of `ExtFit.Record.FitHeader` are read unsigned; before, a value of `0x8000` or
  `2^31` and above was negative or raised
- A record header with the reserved bit 4 set decodes as usual and keeps the bit in `reserved_bits`; before, the
  header byte was skipped and the record body was read as the next header, so damaged files may decode differently
- `type_frame` of `ExtFit.Record.FitHeader` is the raw 4 header bytes; before, a non-ASCII frame was mangled
- The error tuple `{:error, reason, records, rest}` of `ExtFit.Decode.decode/2` now has every record
  before the failure in `records` (the failing file's `FitHeader` too, once it was read), and `rest` starts at the failing record's header
  byte and runs to the end of the input, so `ExtFit.Encode.encode!(records) <> rest` rebuilds the input
- `matched` of `ExtFit.Record.FitCrc` is now `true` or `false` instead of always `nil` (still `nil` with
  `verify_crc: false`); a stored file CRC of `0x0000` is verified too, so it is `false` unless correct
- FIT profile 21.222: `segment_leaderboard_type` value 9 now decodes as `"carrot"` (was `"rival"`);
  `"rival"` moved to 11
- An array `raw_value` and `value` keep the length of the field in the file and may hold `nil` elements
  (`bike_profile` `front_gear` `[39, 53, nil, nil]`, was `[39, 53]`); a byte array keeps its `255` elements
- FIT profile 21.222: existing fields gain subfields (for example `session.total_cycles` resolves to
  `total_pushes` or `total_reps` for some sports) and new fields get names (`session` field 211 is
  `avg_grade_adjusted_speed`), so `FieldData.field` and names change for such files
- Subfield order: a field matching two subfields resolves to the one listed first in the profile now. `workout_step.target_value` of a
  `repeat_until_*` step is `target_speed_zone`, `target_hr_zone`, `target_cadence_zone` or `target_power_zone` for
  such a target (was `repeat_*`) and `repeat_*` for a swim stroke target (was `target_stroke_type`).
  `session.total_cycles` with sub sport `strength_training` or `station` is `total_reps` (was `total_strides`,
  `total_strokes` or `total_pushes` for their sports). `Field.subfields` lists subfields in profile order
- An empty string field's `raw_value` and `value` are `nil` (was `[]`), and so are a developer field's `name` and
  `units` when its `field_description` leaves them empty
- `ExtFit.Processor.record/0` type renamed to `fit_record/0` (`record/0` shadowed the built-in type)

## 0.1.0 (2024-03-29)

Init release
