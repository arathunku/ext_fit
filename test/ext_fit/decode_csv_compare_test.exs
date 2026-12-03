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

  @files ExtFit.Fixtures.dir()

  @test_focus_file System.get_env("EXT_FIT_FOCUS_FILE")

  if @test_focus_file do
    Logger.warning("Single file under test: #{@test_focus_file}")
  end

  @processors [Processor.DefaultProcessor]

  @fit_files ExtFit.Fixtures.top_level()

  # Fixtures without a CSV to compare with, and why.
  @csv_skipped %{"strava-android-app-201.10-b1218918.fit" => "FitCSVTool can't convert it"}

  @compared_files @fit_files -- Map.keys(@csv_skipped)

  # local_timestamp -> it's converted to timezone by default but fit's CSV is timestamp int
  @dropped_fields ~w(local_timestamp unknown)

  # Known ext_fit bugs: the field is left out of the comparison of the file's data messages until
  # the bug is fixed. Each entry is removed by the commit fixing its bug.
  @known_bugs []

  @compared_files
  |> Enum.filter(&(!@test_focus_file || &1 == @test_focus_file))
  |> Enum.map(fn filename ->
    test "ensures #{filename} is matching output from other tools" do
      filename = unquote(filename)

      assert File.exists?(csv_path(filename)),
             "#{csv_path(filename)} is missing, run scripts/generate-dumps-for-test-files or add " <>
               "#{filename} to @csv_skipped"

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

    assert merge_duplicate(big, big) == [big, big]
    assert merge_duplicate(big, "") == big
    assert merge_duplicate("", big) == big
  end

  test "known bug entries name a file that is compared" do
    assert Enum.uniq(for %{file: file} <- @known_bugs, file not in @compared_files, do: file) == []
  end

  test "skipped entries name a fixture without a CSV" do
    assert Map.keys(@csv_skipped) -- @fit_files == []
    assert Enum.filter(Map.keys(@csv_skipped), &File.exists?(csv_path(&1))) == []
  end

  test "an unused known bug is reported and a used one is not" do
    filename = "event_timestamp.fit"
    used = %{file: filename, message: "hr", field: "filtered_bpm", bug: 1}
    stale = %{file: filename, message: "record", field: "heart_rate", bug: 99}
    other_file = %{file: "Activity.fit", message: "record", field: "heart_rate", bug: 99}

    # The hr filtered_bpm of the CSV differs from the decoded one in every hr row.
    pairs = for {record, row} <- decoded_pairs(filename), do: {record, with_filtered_bpm(row, "0")}

    assert unused_known_bugs([used, stale, other_file], filename, pairs) == [stale]
  end

  defp with_filtered_bpm(row, bpm) do
    case Enum.find_index(row, &(&1 == "filtered_bpm")) do
      nil -> row
      index -> List.replace_at(row, index + 1, bpm)
    end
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
  defp csv_rows(filename) do
    filename
    |> get_fit2csv_data()
    |> Enum.drop(1)
    |> Enum.map(&undo_carried_accumulator(filename, &1))
    |> anchor_hr_event_timestamps()
  end

  # FitCSVTool quirk Q7: the CSV holds the hr event_timestamp as seconds since device power on, ext_fit
  # anchors it to the timestamp of an hr message like the FIT SDK (JS utils-hr-mesg.js:104-138): an hr
  # message with a timestamp is the anchor (timestamp + fractional_timestamp at its event_timestamp), the
  # following ones are anchor + (event_timestamp - anchor event_timestamp). The CSV values are anchored
  # the same way here. DefaultProcessor turns the event_timestamp of an hr message with event_timestamp_12
  # into a DateTime and leaves the others as seconds since the FIT epoch.
  @fit_utc_reference_s 631_065_600

  defp anchor_hr_event_timestamps(rows) do
    {rows, _offset} = Enum.map_reduce(rows, nil, &anchor_hr_row/2)

    rows
  end

  # offset: the anchor's time (unix seconds) minus its event_timestamp, nil until the first anchor.
  defp anchor_hr_row(["Data", local, "hr" | fields], offset) do
    values = for [name, value | _] <- Enum.chunk_every(fields, 3), into: %{}, do: {name, value}
    offset = hr_anchor_offset(values) || offset
    date_time? = Map.has_key?(values, "event_timestamp_12")

    {["Data", local, "hr" | anchor_event_timestamp(fields, offset, date_time?)], offset}
  end

  defp anchor_hr_row(row, offset), do: {row, offset}

  # An anchor without an event_timestamp anchors at 0, as the decoder does.
  defp hr_anchor_offset(%{"timestamp" => timestamp} = values) do
    {:ok, date_time, 0} = DateTime.from_iso8601(timestamp)
    {fraction, ""} = values |> Map.get("fractional_timestamp", "0") |> Float.parse()
    {anchor_event_timestamp, ""} = values |> Map.get("event_timestamp", "0") |> Float.parse()

    DateTime.to_unix(date_time) + fraction - anchor_event_timestamp
  end

  defp hr_anchor_offset(_values), do: nil

  defp anchor_event_timestamp(fields, offset, date_time?) do
    fields
    |> Enum.chunk_every(3)
    |> Enum.flat_map(fn
      ["event_timestamp", value, units] when offset != nil ->
        anchored = value |> String.split("|") |> Enum.map_join("|", &anchored_value(&1, offset, date_time?))
        ["event_timestamp", anchored, units]

      chunk ->
        chunk
    end)
  end

  defp anchored_value("", _offset, _date_time?), do: ""

  defp anchored_value(value, offset, date_time?) do
    {event_timestamp, ""} = Float.parse(value)
    unix = event_timestamp + offset

    if date_time? do
      unix |> trunc() |> DateTime.from_unix!() |> DateTime.to_iso8601()
    else
      to_string(unix - @fit_utc_reference_s)
    end
  end

  # FitCSVTool quirk Q8: FitCSVTool decodes the file twice on one Decode instance, the integrity check
  # (CSVTool.java:296 checkFileIntegrity) and then the conversion (CSVTool.java:339 read). The
  # accumulators are created with the instance (Decode.java:164) and nextFile (Decode.java:211-224)
  # doesn't reset them, so the conversion continues from the integrity pass. compressed-speed-distance.fit
  # reads no distance directly to seed the accumulator: the first pass ends at raw 163979 (1/16 m,
  # 40 * 4096 + 139), the conversion's first 12-bit value 0 is below 139 and wraps to 41 * 4096 = 167936,
  # so each CSV record.distance is ext_fit's + 167936 / 16 = 10496.0 m.
  @carried_distance_m 41 * 4096 / 16

  defp undo_carried_accumulator("compressed-speed-distance.fit", ["Data", local, "record" | fields]) do
    ["Data", local, "record" | undo_carried_distance(fields)]
  end

  defp undo_carried_accumulator(_filename, row), do: row

  # The CSV row's fields come as name, value, units triplets.
  defp undo_carried_distance(["distance", value, units | rest]) do
    {distance, ""} = Float.parse(value)
    ["distance", to_string(distance - @carried_distance_m), units | undo_carried_distance(rest)]
  end

  defp undo_carried_distance([name, value, units | rest]), do: [name, value, units | undo_carried_distance(rest)]
  # What is left after the last triplet: nothing, or the padding of a short row.
  defp undo_carried_distance(rest), do: rest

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
    byte_fields = base_type_fields(record, :byte)

    record
    |> field_data_values()
    |> Enum.map(fn {name, value} ->
      value = if to_string(name) in byte_fields, do: as_csv_bytes(value), else: value

      {normalize_name(name), normalize_value(value)}
    end)
    |> Enum.filter(fn {name, _} -> name not in @dropped_fields end)
    |> Enum.reduce([], fn {name, value}, acc ->
      if Enum.find(acc, &(elem(&1, 0) == name)) do
        Enum.map(acc, fn
          {^name, found_value} ->
            {name, merge_duplicate(found_value, value)}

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
        |> String.split("|")
        |> drop_invalid_expansion(Map.get(invalid_expansions, name), decoded_count(record_values, name))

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
  # An accumulated component is the exception: Java adds the all-ones bits to its accumulator,
  # which the field's own value seeds (null_compressed_speed_dist.fit distance 41.21 -> 511.94),
  # so its last value is dropped whatever it is, but only when the CSV has more values than ext_fit.
  defp invalid_source_expansions(%FitData{fields: fields}) do
    for %{value: nil, field_def: %FieldDefinition{field: %{components: components}}} <- fields,
        component <- components,
        into: %{},
        do: {to_string(component.name), invalid_expansion(component)}
  end

  defp invalid_source_expansions(_definition), do: %{}

  defp invalid_expansion(%{is_accumulated: true}), do: :accumulated

  defp invalid_expansion(%{bits: bits, scale: scale, offset: offset}),
    do: normalize_value((2 ** bits - 1) / (scale || 1) - (offset || 0))

  defp drop_invalid_expansion(values, nil, _decoded_count), do: values

  defp drop_invalid_expansion(values, :accumulated, decoded_count) do
    if length(values) > decoded_count, do: Enum.drop(values, -1), else: values
  end

  defp drop_invalid_expansion(values, expansion, _decoded_count) do
    if normalize_value(List.last(values)) == expansion, do: Enum.drop(values, -1), else: values
  end

  defp decoded_count(record_values, name) do
    case List.keyfind(record_values, name, 0) do
      nil -> 0
      {_name, values} when is_list(values) -> length(values)
      {_name, _value} -> 1
    end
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

  # FitCSVTool quirk Q6: Java marks each invalid array element on its own, bytes included, so a 0xFF
  # inside a byte array prints as an empty slot ("168||36"), ext_fit keeps the byte like JS
  # stream.js:215-228 and Python decoder.py:370-385. A 255 in a byte array compares as an empty slot.
  defp as_csv_bytes(values) when is_list(values), do: Enum.map(values, &if(&1 == 255, do: nil, else: &1))
  defp as_csv_bytes(value), do: value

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

  # FitCSVTool quirk Q3: an all-null string field is left out of the CSV row, ext_fit keeps it as `nil`.
  defp field_data_values(%{fields: fields}) do
    fields
    |> Enum.reject(&(match?(%{field_def: %{base_type: %{name: :string}}}, &1) and is_nil(&1.value)))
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

  defp csv_path(filename), do: Path.join(@files, String.replace_suffix(filename, ".fit", ".csv"))

  defp get_fit2csv_data(filename) do
    filename
    |> csv_path()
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

  # A field decoded twice in a record (its own value and a component's) prints once in the CSV when
  # one of them is invalid: ext_fit keeps the invalid one as nil, FitCSVTool leaves it out.
  def merge_duplicate("", value), do: value
  def merge_duplicate(found_value, ""), do: found_value
  def merge_duplicate(found_value, value), do: [found_value, value] |> List.flatten() |> collapse()

  # Unwraps a single value, for values that are already normalized. FitCSVTool quirk Q6: Java prints
  # an all-invalid array as one empty slot per element ("||"), ext_fit decodes it as a single nil like
  # the JS and Python SDKs, so an array of empty slots compares as one empty value.
  def collapse([v]), do: v

  def collapse(values) do
    if Enum.all?(values, &(&1 == "")), do: "", else: values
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
