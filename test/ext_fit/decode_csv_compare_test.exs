defmodule ExtFit.DecodeCsvCompareTest do
  use ExUnit.Case, async: true

  alias ExtFit.Decode
  alias ExtFit.Field
  alias ExtFit.Processor
  alias ExtFit.Record
  alias ExtFit.Record.FitCrc
  alias ExtFit.Record.FitData
  alias ExtFit.Record.FitHeader
  alias ExtFit.Types.FieldDefinition

  require Logger

  @files __DIR__ |> Path.join("../support/files") |> Path.expand()

  @test_focus_file System.get_env("EXT_FIT_FOCUS_FILE")

  if @test_focus_file do
    Logger.warning("Single file under test: #{@test_focus_file}")
  end

  @processors [Processor.DefaultProcessor]

  @test_valid_files [
    "2023-06-04-garmin-955-running.fit",
    "2013-02-06-12-11-14.fit",
    "2015-10-13-08-43-15.fit",
    "20170518-191602-1740899583.fit",
    "Activity.fit",
    "DeveloperData.fit",
    "Edge810-Vector-2013-08-16-15-35-10.fit",
    "MonitoringFile.fit",
    "Settings.fit",
    "Settings2.fit",
    "WeightScaleMultiUser.fit",
    "WeightScaleSingleUser.fit",
    "WorkoutCustomTargetValues.fit",
    "WorkoutIndividualSteps.fit",
    "WorkoutRepeatGreaterThanStep.fit",
    "WorkoutRepeatSteps.fit",
    "activity-large-fenxi2-multisport.fit",
    "activity-settings.fit",
    "activity-small-fenix2-run.fit",
    "antfs-dump.63.fit",
    "avg-speed.fit",
    "compressed-speed-distance.fit",
    "coros-pace-2-cycling-misaligned-fields.fit",
    "developer-types-sample.fit",
    "event_timestamp.fit",
    "garmin-edge-500-activity.fit",
    "garmin-edge-820-bike.fit",
    "garmin-fenix-5-bike.fit",
    "garmin-fenix-5-run.fit",
    "garmin-fenix-5-walk.fit",
    "garmin-fr935-cr.fit",
    "null_compressed_speed_dist.fit",
    "sample-activity-indoor-trainer.fit",
    "sample-activity.fit"
    # skip strava, FitCSVTool fails on it, it's invalid at the end
    # "strava-android-app-201.10-b1218918.fit"
  ]

  # local_timestamp -> it's converted to timezone by default but fit's CSV is timestamp int
  @dropped_fields ~w(local_timestamp unknown)

  # Known ext_fit bugs: the field is left out of the comparison of the file's data messages until
  # the bug is fixed. Each entry is removed by the commit fixing its bug.
  @known_bugs [
    # Bug 1: hr.event_timestamp, the 12-bit event_timestamp accumulator is never seeded and the
    # absolute time is anchored to the last timestamp of any message.
    %{file: "garmin-fr935-cr.fit", message: "hr", field: "event_timestamp", bug: 1},
    %{file: "event_timestamp.fit", message: "hr", field: "event_timestamp", bug: 1},
    # Bug 1: record.distance from compressed_speed_distance, the accumulator is never seeded.
    %{file: "compressed-speed-distance.fit", message: "record", field: "distance", bug: 1},
    # Bug 5: record.enhanced_speed, the nested component of compressed_speed_distance -> speed is
    # read from the parent field's bits instead of the speed value.
    %{file: "compressed-speed-distance.fit", message: "record", field: "enhanced_speed", bug: 5},
    # Bug 7: the profile generator stores subfields in reverse order, so when two subfields match
    # the wrong one wins: step 3 (repeat_until_hr_greater_than, target_type heart_rate) decodes
    # target_value as repeat_hr, the profile order (and FitCSVTool) gives target_hr_zone.
    %{file: "WorkoutRepeatGreaterThanStep.fit", message: "workout_step", field: "repeat_hr", bug: 7},
    %{file: "WorkoutRepeatGreaterThanStep.fit", message: "workout_step", field: "target_hr_zone", bug: 7},
    # Bug 8: an all-invalid array source (compressed_speed_distance FF FF FF) still expands its
    # components, adding speed 40.95 and distance 255.94 next to the real values; enhanced_speed
    # also gets 655.35 because the nested component re-reads the parent field (bug 5).
    %{file: "null_compressed_speed_dist.fit", message: "record", field: "speed", bug: 8},
    %{file: "null_compressed_speed_dist.fit", message: "record", field: "distance", bug: 8},
    %{file: "null_compressed_speed_dist.fit", message: "record", field: "enhanced_speed", bug: 8}
  ]

  @test_valid_files
  |> Enum.filter(&(!@test_focus_file || &1 == @test_focus_file))
  |> Enum.map(fn filename ->
    test "ensures #{filename} is matching output from other tools" do
      filename = unquote(filename)

      records = decode_records(filename)
      fit2csv = csv_rows(filename)

      assert length(records) == length(fit2csv)

      mismatches =
        records
        |> Enum.zip(fit2csv)
        # CSV line number, line 1 is the header
        |> Enum.with_index(2)
        |> Enum.flat_map(fn {{record, row}, line} -> compare_row(filename, line, record, row) end)

      summary =
        Enum.frequencies_by(mismatches, fn m ->
          {m.message, (m.ext_fit ++ m.fit2csv) |> Enum.map(&elem(&1, 0)) |> Enum.uniq() |> Enum.sort()}
        end)

      assert {summary, Enum.take(mismatches, 5)} == {%{}, []}

      assert unused_known_bugs(@known_bugs, filename, Enum.zip(records, fit2csv)) == []
    end
  end)

  test "normalize_value keeps integers above 2^53 exact" do
    assert normalize_value("9007199254740993") == "9007199254740993.00"
    assert normalize_value(9_007_199_254_740_993) == "9007199254740993.00"
    assert normalize_value("5") == "5.00"
    assert normalize_value("-5.456") == "-5.46"
    assert normalize_value("1e2") == "100.00"
    assert normalize_value("abc") == "abc"
    assert normalize_value("12abc") == "12abc"
    assert normalize_value("-0") == "-0.00"
  end

  test "merging duplicate fields does not renormalize already normalized values" do
    big = normalize_value("9007199254740993")

    assert collapse([big, big]) == [big, big]
    assert collapse([big, ""]) == big
  end

  test "known bug entries name a file that is compared" do
    assert Enum.uniq(for %{file: file} <- @known_bugs, file not in @test_valid_files, do: file) == []
  end

  test "an unused known bug is reported and a used one is not" do
    filename = "compressed-speed-distance.fit"
    used = %{file: filename, message: "record", field: "distance", bug: 1}
    stale = %{file: filename, message: "record", field: "heart_rate", bug: 99}
    other_file = %{file: "Activity.fit", message: "record", field: "heart_rate", bug: 99}

    assert unused_known_bugs([used, stale, other_file], filename, decoded_pairs(filename)) == [stale]
  end

  defp compare_row(filename, line, record, row) do
    excluded = excluded_fields(filename, record)
    {record_values, row_values} = compared_values(record, row, excluded)

    # The message name (CSV column 3) is compared too, ahead of the fields.
    record_values = [{:message, normalize_name(Record.name(record))} | record_values]
    row_values = [{:message, normalize_name(Enum.at(row, 2))} | row_values]

    if record_values == row_values do
      []
    else
      [
        %{
          line: line,
          message: Record.name(record),
          ext_fit: record_values -- row_values,
          fit2csv: row_values -- record_values
        }
      ]
    end
  end

  defp decode_records(filename) do
    filename
    |> read_file()
    |> Decode.decode!(processors: @processors)
    |> Enum.filter(&(&1.__struct__ not in [FitCrc, FitHeader]))
  end

  # First row is headers
  defp csv_rows(filename), do: filename |> get_fit2csv_data() |> Enum.drop(1)

  defp decoded_pairs(filename), do: Enum.zip(decode_records(filename), csv_rows(filename))

  defp compared_values(record, row, excluded) do
    record_values = record |> record_values() |> Enum.reject(&(elem(&1, 0) in excluded))
    row_values = record |> row_values(row, record_values) |> Enum.reject(&(elem(&1, 0) in excluded))

    {record_values, row_values}
  end

  # A known bug is stale when its field never differs from the CSV in the file, the bug is fixed and
  # the entry has to go.
  defp unused_known_bugs(bugs, filename, pairs) do
    for %{file: ^filename} = bug <- bugs,
        not Enum.any?(pairs, fn {record, row} -> known_bug_differs?(bug, record, row) end),
        do: bug
  end

  defp known_bug_differs?(%{message: message, field: field}, %FitData{} = record, row) do
    if to_string(Record.name(record)) == message do
      {record_values, row_values} = compared_values(record, row, misaligned_data_fields(record))

      List.keyfind(record_values, field, 0) != List.keyfind(row_values, field, 0)
    else
      false
    end
  end

  defp known_bug_differs?(_bug, _record, _row), do: false

  defp excluded_fields(filename, %FitData{} = record) do
    message = to_string(Record.name(record))
    known_bugs = for %{file: ^filename, message: ^message, field: field} <- @known_bugs, do: field

    known_bugs ++ misaligned_data_fields(record)
  end

  defp excluded_fields(_filename, _definition), do: []

  # FitCSVTool quirk Q1: a misaligned field's value comes from a stale shared buffer in the Java SDK
  # (garbage such as timer_trigger 16259187), ext_fit decodes it as bytes.
  defp misaligned_data_fields(%FitData{def_mesg: %{field_defs: field_defs}}) do
    for %{field: field} = field_def <- field_defs,
        misaligned?(field_def),
        name <- [field.name | Enum.map(field.subfields, & &1.name)],
        do: to_string(name)
  end

  # The decoder replaces the base type of a field whose size is not a multiple of the declared
  # base type size with byte (ExtFit.Types.FieldDefinition), so the declared size comes from the
  # profile.
  defp misaligned?(%{base_type: %{name: :byte}, size: size, field: %{type: type}}) do
    declared_size = declared_base_type(type).size

    declared_size > 1 and rem(size, declared_size) != 0
  end

  defp misaligned?(_field_def), do: false

  defp declared_base_type(type), do: Map.get(type, :base_type, type)

  defp record_values(record) do
    record
    |> field_data_values()
    |> Enum.map(fn {name, value} -> {normalize_name(name), normalize_value(value)} end)
    |> Enum.filter(fn {name, _} -> name not in @dropped_fields end)
    |> Enum.reduce([], fn {name, value}, acc ->
      if Enum.find(acc, &(elem(&1, 0) == name)) do
        Enum.map(acc, fn
          {^name, found_value} ->
            {name, [found_value, value] |> List.flatten() |> collapse()}

          elem ->
            elem
        end)
      else
        [{name, value} | acc]
      end
    end)
    |> Enum.sort()
  end

  defp row_values(record, row, record_values) do
    invalid_expansions = invalid_source_expansions(record)
    string_fields = base_type_fields(record, :string)
    float32_fields = base_type_fields(record, :float32)

    row
    |> Enum.drop(3)
    |> Enum.chunk_every(3)
    |> Enum.filter(&(hd(&1) != ""))
    |> Enum.map(fn [name, value, _units] ->
      name = normalize_name(name)

      values =
        value
        |> String.trim_trailing("||")
        |> String.split("|")
        |> drop_invalid_expansion(Map.get(invalid_expansions, name))

      values = if name in float32_fields, do: Enum.map(values, &as_float32/1), else: values

      value = normalize_value(values)
      value = if name in string_fields, do: keep_string_head(value, record_values, name), else: value

      {name, value}
    end)
    |> Enum.filter(fn {name, _} -> name not in @dropped_fields end)
    |> Enum.sort()
  end

  # FitCSVTool quirk Q2: the Java SDK (Decode.java:1072-1150) expands the components of a field
  # whose own value is invalid and appends them last ("own|expanded", or "expanded" when the
  # message has no own value), ext_fit (like JS decoder.js:566 and Python decoder.py:482) skips
  # invalid sources. Java doesn't expand further from those values, so only direct components of
  # an invalid field read from the file are affected. The last CSV value is dropped only when it
  # is the component's all-ones bits, scaled and offset like the target, so a real value stays.
  defp invalid_source_expansions(%FitData{fields: fields}) do
    for %{value: nil, field_def: %FieldDefinition{field: %{components: components}}} <- fields,
        component <- components,
        into: %{},
        do: {to_string(component.name), invalid_expansion(component)}
  end

  defp invalid_source_expansions(_definition), do: %{}

  defp invalid_expansion(%{bits: bits, scale: scale, offset: offset}),
    do: normalize_value((2 ** bits - 1) / (scale || 1) - (offset || 0))

  defp drop_invalid_expansion(values, nil), do: values

  defp drop_invalid_expansion(values, expansion) do
    if normalize_value(List.last(values)) == expansion, do: Enum.drop(values, -1), else: values
  end

  defp base_type_fields(record, base_type) do
    for %{field_def: %{base_type: %{name: ^base_type}}} = field_data <- Map.get(record, :fields, []),
        do: to_string(Field.name(field_data))
  end

  # FitCSVTool quirk Q5: Java prints a float32 at float32 precision (the shortest string, 5.245),
  # ext_fit holds the same float32 widened to a double (5.244999885559082), and rounding to two
  # decimals splits them (5.25 vs 5.24). The CSV number is rounded to the nearest float32 first.
  defp as_float32(value) do
    case Float.parse(value) do
      {number, ""} ->
        <<float32::float-32>> = <<number::float-32>>
        to_string(float32)

      _ ->
        value
    end
  end

  # FitCSVTool quirk Q4: Java splits a string field on every null byte and prints each
  # non-trailing piece (FieldBase.java:1148-1149 `split("\0")`, sport.name "bike|r track|..."),
  # ext_fit stops at the first null like JS stream.js:173-183. The CSV value of a string field is
  # accepted when its first element is ext_fit's value.
  defp keep_string_head(value, record_values, name) do
    case List.keyfind(record_values, name, 0) do
      {^name, known} when is_list(value) and hd(value) == known -> known
      _ -> value
    end
  end

  defp read_file(name) do
    path = Path.join(@files, name)
    {:ok, file} = File.open(path, [:binary, :read])
    data = IO.binread(file, :eof)
    File.close(file)

    data
  end

  # FitCSVTool quirk Q3: an all-null string field is left out of the CSV row, ext_fit keeps it (as `[]`
  # until bug 2, the decoder returning `[]` instead of `nil` for an empty string, is fixed).
  defp field_data_values(%{fields: fields}) do
    fields
    |> Enum.reject(&(match?(%{field_def: %{base_type: %{name: :string}}}, &1) and &1.value in [nil, []]))
    |> Enum.map(&{Field.name(&1), &1.value})
  end

  defp field_data_values(%{field_defs: defs, dev_field_defs: dev_field_defs}),
    do: Enum.map(defs ++ dev_field_defs, &{Field.name(&1), to_string(element_count(&1))})

  # FitCSVTool quirk Q1: a misaligned field counts size / declared base type size elements (0 for a
  # 1-byte uint32), ext_fit counts bytes.
  defp element_count(field_def) do
    if misaligned?(field_def) do
      div(field_def.size, declared_base_type(field_def.field.type).size)
    else
      div(field_def.size, field_def.base_type.size)
    end
  end

  defp get_fit2csv_data(filename) do
    filename = String.replace_suffix(filename, ".fit", ".csv")

    @files
    |> Path.join(filename)
    |> File.stream!()
    |> CSV.decode!()
    |> Enum.to_list()
  end

  defp normalize_name("unknown_" <> _), do: "unknown"
  defp normalize_name(name), do: to_string(name)

  def normalize_value(v) when is_number(v), do: normalize_value(to_string(v))

  def normalize_value(v) when is_list(v), do: v |> Enum.map(&normalize_value/1) |> collapse()

  def normalize_value(%DateTime{} = dt),
    do: dt |> DateTime.truncate(:second) |> DateTime.to_iso8601() |> normalize_value()

  def normalize_value(%NaiveDateTime{} = ndt), do: ndt |> DateTime.from_naive!("Etc/UTC") |> normalize_value()

  def normalize_value(nil), do: ""

  def normalize_value(v) when is_binary(v) do
    v = String.downcase(v)

    case parse_number(v) do
      {:ok, number} -> number |> Decimal.round(2) |> Decimal.to_string()
      :error -> v
    end
  end

  # Drops empty slots and unwraps a single value, for values that are already normalized.
  # Hides bug 6 (ext_fit arrays drop invalid elements, FitCSVTool keeps an empty slot), remove
  # with its fix.
  def collapse(values) do
    case Enum.filter(values, &(&1 != "")) do
      [] -> ""
      [v] -> v
      list -> list
    end
  end

  # Integer.parse first: a Float would lose the digits of an integer above 2^53.
  defp parse_number(v) do
    with {_integer, rest} when rest != "" <- Integer.parse(v),
         {number, ""} <- Float.parse(v) do
      {:ok, Decimal.from_float(number)}
    else
      {_integer, ""} -> {:ok, Decimal.new(v)}
      _ -> :error
    end
  end
end
