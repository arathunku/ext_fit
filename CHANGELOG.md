# Changelog

<!-- ### Bug fixes -->
<!-- ### Enhancements -->
<!-- ### Backwards incompatible changes -->

## Unreleased

### Enhancements

- FIT profile updated from 21.126 to 21.222 (new messages such as `training_settings`, `battery`, the
  `hsa_*` Health SDK logging messages and `skin_temp_overnight`, plus new enum values)

### Bug fixes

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

### Backwards incompatible changes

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
