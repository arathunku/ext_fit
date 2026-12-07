defmodule ExtFit.DecodeTest do
  use ExUnit.Case, async: true

  alias ExtFit.Chunk
  alias ExtFit.Decode
  alias ExtFit.Field
  alias ExtFit.Profile.Messages
  alias ExtFit.Record
  alias ExtFit.Record.FitCrc
  alias ExtFit.Record.FitData
  alias ExtFit.Record.FitDefinition
  alias ExtFit.Record.FitHeader
  alias ExtFit.Types

  doctest Decode

  @files ExtFit.Fixtures.dir()

  @fit_files ExtFit.Fixtures.top_level()
  @invalid_files ExtFit.Fixtures.invalid()

  # Fixtures left out of the decode invariants, and why. Each one must still fail to decode.
  @invariants_skipped %{
    "strava-android-app-201.10-b1218918.fit" =>
      "decoding stops at an undefined local message (Missing mesg num: 11), pinned in its own test"
  }

  # What Decode.decode/1 does today with each file in invalid/: {:ok, record count, FitCrc records'
  # {crc, matched}} or {:error, message, record count, bytes left}. The owner of
  # framing and error handling may change these outcomes deliberately, the pin is updated with it.
  @invalid_outcomes %{
    "activity-activity-filecrc.fit" => {:ok, 68, [{41_429, true}, {45_525, false}]},
    "activity-filecrc.fit" => {:ok, 34, [{45_525, false}]},
    "activity-settings-corruptheader.fit" => {:error, "Invalid type frame: \".GIT\"", 34, 83},
    "activity-settings-nodata.fit" => {:error, "Invalid architecture: 10", 35, 3},
    "activity-unexpected-eof.fit" => {:error, "Truncated data message, local mesg num: 5", 32, 17},
    "elemnt-bolt-no-application-id-inside-developer-data-id.fit" => {:ok, 190, [{7039, true}]}
  }

  test "reads Activity.fit file" do
    filename = "Activity.fit"
    file = read_file(filename)

    {:ok, records} = Decode.decode(file)

    assert hd(records) == %FitHeader{
             __chunk__: %Chunk{index: 0, offset: 0, size: 12},
             header_size: 12,
             proto_ver: 16,
             profile_ver: 100,
             body_size: 757,
             type_frame: ".FIT"
           }

    assert List.last(records) == %FitCrc{
             crc: 41_429,
             matched: true,
             __chunk__: %Chunk{index: 33, offset: 769, size: 2}
           }
  end

  test "reads Settings.fit file" do
    filename = "Settings.fit"
    file = read_file(filename)

    {:ok, records} = Decode.decode(file)
    header = hd(records)

    assert header == %FitHeader{
             header_size: 14,
             type_frame: ".FIT",
             proto_ver: 16,
             profile_ver: 1300,
             body_size: 1271,
             crc: nil,
             __chunk__: %Chunk{index: 0, offset: 0, size: 14}
           }
  end

  test "reads DeveloperData.fit" do
    filename = "DeveloperData.fit"
    file = read_file(filename)

    {:ok, records} = Decode.decode(file)
    header = hd(records)

    assert header == %FitHeader{
             body_size: 162,
             crc: %FitCrc{crc: 53_438, matched: true},
             header_size: 14,
             profile_ver: 1640,
             proto_ver: 32,
             type_frame: ".FIT",
             __chunk__: %Chunk{index: 0, offset: 0, size: 14}
           }
  end

  test "reads avg-speed.fit" do
    filename = "avg-speed.fit"
    file = read_file(filename)

    {:ok, records} = Decode.decode(file)
    header = hd(records)
    data_records = Enum.drop(records, 1)

    assert header == %FitHeader{
             body_size: 715_710,
             crc: %FitCrc{crc: 23_070, matched: true},
             header_size: 14,
             profile_ver: 2027,
             proto_ver: 32,
             type_frame: ".FIT",
             __chunk__: %Chunk{index: 0, offset: 0, size: 14}
           }

    session = Enum.find(data_records, &(Record.name(&1) == :session && &1.__struct__ == FitData))
    avg_speed = Enum.find(session.fields, &(Field.name(&1) == :avg_speed))
    assert avg_speed.value == 5.86
  end

  test "an all-null string field decodes as invalid - avg-speed.fit" do
    descriptors =
      "avg-speed.fit"
      |> read_file()
      |> Decode.decode!()
      |> Record.records_by_message(:device_info)
      |> Enum.flat_map(&Record.fields_by_name(&1, :descriptor))
      |> Enum.reject(&(&1.value == "ELEMNT 297E"))

    assert Enum.map(descriptors, &{&1.raw_value, &1.value}) == List.duplicate({nil, nil}, 13)
  end

  test "an all-null field_description units leaves the developer field without units" do
    records = "20170518-191602-1740899583.fit" |> read_file() |> Decode.decode!()

    [description] =
      records
      |> Record.records_by_message(:field_description)
      |> Enum.filter(&match?([%{value: "Drag Factor"}], Record.fields_by_name(&1, :field_name)))

    assert [%{raw_value: nil, value: nil}] = Record.fields_by_name(description, :units)

    [drag_factor | _] =
      for %FitData{} = record <- records, field <- Record.fields_by_name(record, "Drag Factor"), do: field

    assert %Types.DevField{name: "Drag Factor", units: nil} = drag_factor.field
    assert drag_factor.units == nil
  end

  test "compressed fields compressed-speed-distance.fit" do
    filename = "compressed-speed-distance.fit"
    file = read_file(filename)

    {:ok, records} = Decode.decode(file)
    header = hd(records)
    data_records = Enum.drop(records, 1)

    assert header == %FitHeader{
             body_size: 5771,
             crc: nil,
             header_size: 12,
             profile_ver: 57,
             proto_ver: 0,
             type_frame: ".FIT",
             __chunk__: %Chunk{index: 0, offset: 0, size: 12}
           }

    compressed_speed_distance = data_records |> Enum.drop(26) |> Enum.take(3)

    values =
      compressed_speed_distance
      |> Enum.map(fn
        %FitData{} = record ->
          Enum.filter(record.fields, &(Field.name(&1) in ~w(speed distance cadence)a))

        _ ->
          nil
      end)
      |> Enum.map(fn fields -> Enum.map(fields, &{Field.name(&1), &1.value}) end)

    assert values == [
             [{:speed, 3.54}, {:distance, 0.0}, {:cadence, nil}],
             [{:speed, 3.55}, {:distance, 14.25}, {:cadence, 88}],
             [{:speed, 0.0}, {:distance, 18.875}, {:cadence, 34}]
           ]
  end

  test "a nested component expands from its parent component's value - compressed-speed-distance.fit" do
    speeds =
      "compressed-speed-distance.fit"
      |> read_file()
      |> Decode.decode!()
      |> Record.records_by_message(:record)
      |> Enum.map(fn record ->
        {Enum.map(Record.fields_by_name(record, :speed), & &1.value),
         Enum.map(Record.fields_by_name(record, :enhanced_speed), & &1.value)}
      end)

    assert Enum.take(speeds, 4) == [{[], []}, {[3.54], [3.54]}, {[3.55], [3.55]}, {[0.0], [0.0]}]
    assert Enum.reject(speeds, fn {speed, enhanced_speed} -> speed == enhanced_speed end) == []
  end

  test "an all-invalid compressed_speed_distance expands no component values - null_compressed_speed_dist.fit" do
    [record | _] =
      "null_compressed_speed_dist.fit"
      |> read_file()
      |> Decode.decode!()
      |> Record.records_by_message(:record)

    assert [%{raw_value: nil, value: nil}] = Record.fields_by_name(record, :compressed_speed_distance)

    values = for field <- record.fields, field.value != nil, do: {Field.name(field), field.value}

    assert Enum.filter(values, &(elem(&1, 0) in ~w(speed distance enhanced_speed)a)) == [
             {:distance, 2.19},
             {:speed, 2.57},
             {:enhanced_speed, 2.57}
           ]
  end

  test "an array keeps an invalid element as nil in its slot - Settings.fit" do
    [bike_profile | _] =
      "Settings.fit"
      |> read_file()
      |> Decode.decode!()
      |> Record.records_by_message(:bike_profile)

    assert [%{raw_value: [39, 53, nil, nil], value: [39, 53, nil, nil]}] =
             Record.fields_by_name(bike_profile, :front_gear)
  end

  test "a byte array keeps its 0xFF bytes - event_timestamp.fit" do
    # CSV line 4851, FitCSVTool prints the 0xFF byte as an empty slot: "168||36|40|...".
    raw_values =
      for hr <- "event_timestamp.fit" |> read_file() |> Decode.decode!() |> Record.records_by_message(:hr),
          %{raw_value: raw_value} <- Record.fields_by_name(hr, :event_timestamp_12),
          Enum.take(raw_value, -4) == [227, 41, 65, 65],
          do: raw_value

    assert raw_values == [[168, 255, 36, 40, 5, 130, 74, 123, 227, 41, 65, 65]]
  end

  test "ensure compressed values are shifted and scaled - event_timestamp.fit" do
    filename = "event_timestamp.fit"
    file = read_file(filename)
    {:ok, records} = Decode.decode(file)

    assert length(records) == 6250

    assert hd(records) == %FitHeader{
             body_size: 58_949,
             __chunk__: %Chunk{index: 0, offset: 0, size: 14},
             crc: %FitCrc{crc: 46_851, matched: true},
             header_size: 14,
             profile_ver: 2032,
             proto_ver: 16,
             type_frame: ".FIT"
           }

    field_data_values =
      records
      |> Enum.at(-254)
      |> Map.fetch!(:fields)
      |> Enum.map(&{Field.name(&1), &1.value})
      |> Enum.filter(&(elem(&1, 0) == :event_timestamp))
      |> Enum.map(fn {k, v} -> {k, DateTime.truncate(v, :second)} end)

    assert field_data_values ==
             [
               {:event_timestamp, ~U[2017-06-13 14:44:06Z]},
               {:event_timestamp, ~U[2017-06-13 14:44:07Z]},
               {:event_timestamp, ~U[2017-06-13 14:44:07Z]},
               {:event_timestamp, ~U[2017-06-13 14:44:08Z]},
               {:event_timestamp, ~U[2017-06-13 14:44:08Z]},
               {:event_timestamp, ~U[2017-06-13 14:44:09Z]},
               {:event_timestamp, ~U[2017-06-13 14:44:09Z]},
               {:event_timestamp, ~U[2017-06-13 14:44:10Z]}
             ]
  end

  describe "hr event_timestamp anchoring" do
    # hr (132) definition, local message 0: timestamp (num 253, uint32),
    # fractional_timestamp (num 0, uint16), event_timestamp (num 9, uint32)
    @hr_anchor_def <<0x40, 0, 0, 132::16-little, 3, 253, 4, 0x86, 0, 2, 0x84, 9, 4, 0x86>>
    # local message 1: event_timestamp only
    @hr_plain_def <<0x41, 0, 0, 132::16-little, 1, 9, 4, 0x86>>
    # local message 2: timestamp only
    @hr_timestamp_def <<0x42, 0, 0, 132::16-little, 1, 253, 4, 0x86>>
    # record (20) definition, local message 3: timestamp only
    @record_timestamp_def <<0x43, 0, 0, 20::16-little, 1, 253, 4, 0x86>>

    test "an hr message anchors the event_timestamps after it, a new anchor replaces it" do
      records =
        decode_body([
          @hr_anchor_def,
          @hr_plain_def,
          # anchor: timestamp 1000 s + 0.5 s at event_timestamp 10.5 s (1024 ticks per second)
          <<0x00, 1000::32-little, 16_384::16-little, 10_752::32-little>>,
          # 2.5 s after the anchor
          <<0x01, 13_312::32-little>>,
          # a new anchor: timestamp 2000 s at event_timestamp 20 s
          <<0x00, 2000::32-little, 0::16-little, 20_480::32-little>>,
          # 1.25 s after the second anchor
          <<0x01, 21_760::32-little>>
        ])

      assert hr_event_timestamps(records) == [1000.5, 1003.0, 2000.0, 2001.25]
    end

    test "an invalid fractional_timestamp anchors at the timestamp" do
      records =
        decode_body([
          @hr_anchor_def,
          @hr_plain_def,
          # anchor: timestamp 1000 s, invalid fractional_timestamp, event_timestamp 10 s
          <<0x00, 1000::32-little, 0xFFFF::16-little, 10_240::32-little>>,
          # 3 s after the anchor
          <<0x01, 13_312::32-little>>
        ])

      assert hr_event_timestamps(records) == [1000.0, 1003.0]
    end

    test "a fractional_timestamp array anchors at the timestamp" do
      records =
        decode_body([
          # hr definition, local message 0: fractional_timestamp is two uint16 elements
          <<0x40, 0, 0, 132::16-little, 3, 253, 4, 0x86, 0, 4, 0x84, 9, 4, 0x86>>,
          @hr_plain_def,
          # anchor: timestamp 1000 s, fractional_timestamp [0.5, 0.5], event_timestamp 10 s
          <<0x00, 1000::32-little, 16_384::16-little, 16_384::16-little, 10_240::32-little>>,
          # 3 s after the anchor
          <<0x01, 13_312::32-little>>
        ])

      assert hr_event_timestamps(records) == [1000.0, 1003.0]
    end

    test "an anchor whose first event_timestamp element is invalid anchors at 0" do
      records =
        decode_body([
          # hr definition, local message 0: timestamp and event_timestamp as two uint32 elements
          <<0x40, 0, 0, 132::16-little, 2, 253, 4, 0x86, 9, 8, 0x86>>,
          @hr_plain_def,
          # anchor: timestamp 1000 s, event_timestamp [invalid, 10 s]
          <<0x00, 1000::32-little, 0xFFFFFFFF::32-little, 10_240::32-little>>,
          # 3 s
          <<0x01, 3072::32-little>>
        ])

      assert hr_event_timestamps(records) == [nil, 1010.0, 1003.0]
    end

    test "a compressed timestamp header anchors the hr message" do
      records =
        decode_body([
          # hr definition, local message 0: event_timestamp only
          <<0x40, 0, 0, 132::16-little, 1, 9, 4, 0x86>>,
          # compressed timestamp header, local message 0, time offset 10 (timestamp 10 s),
          # at event_timestamp 5.5 s (1024 ticks per second)
          <<0x8A, 5632::32-little>>,
          # 8 s, 2.5 s after the anchor's event_timestamp
          <<0x00, 8192::32-little>>
        ])

      assert hr_event_timestamps(records) == [10.0, 12.5]
    end

    test "a non-hr message neither anchors nor moves the anchor of hr messages" do
      records =
        decode_body([
          @hr_anchor_def,
          @hr_plain_def,
          @record_timestamp_def,
          # a record with timestamp 5000 before any hr anchor
          <<0x03, 5000::32-little>>,
          # 2 s, offset 0 before the first anchor
          <<0x01, 2048::32-little>>,
          # anchor: timestamp 1000 s at event_timestamp 10 s
          <<0x00, 1000::32-little, 0::16-little, 10_240::32-little>>,
          # a record with timestamp 9000 after the anchor
          <<0x03, 9000::32-little>>,
          # 13 s, 3 s after the anchor
          <<0x01, 13_312::32-little>>
        ])

      assert hr_event_timestamps(records) == [2.0, 1000.0, 1003.0]
    end

    test "an hr message with an invalid timestamp continues from the previous anchor" do
      records =
        decode_body([
          @hr_anchor_def,
          # anchor: timestamp 1000 s at event_timestamp 10 s
          <<0x00, 1000::32-little, 0::16-little, 10_240::32-little>>,
          # invalid timestamp, event_timestamp 12 s
          <<0x00, 0xFFFFFFFF::32-little, 0::16-little, 12_288::32-little>>
        ])

      assert hr_event_timestamps(records) == [1000.0, 1002.0]
    end

    test "an hr message before any anchor keeps its event_timestamp" do
      records = decode_body([@hr_plain_def, <<0x01, 2048::32-little>>])

      assert hr_event_timestamps(records) == [2.0]
    end

    test "an anchor without a direct event_timestamp anchors at 0" do
      records =
        decode_body([
          @hr_plain_def,
          @hr_timestamp_def,
          # anchor: timestamp 1000 s, no event_timestamp
          <<0x02, 1000::32-little>>,
          # 2 s
          <<0x01, 2048::32-little>>
        ])

      assert hr_event_timestamps(records) == [1002.0]
    end
  end

  test "ensure decoding continues on mismatched field size" do
    records =
      "coros-pace-2-cycling-misaligned-fields.fit"
      |> read_file()
      |> Decode.decode!()

    assert length(records) == 11_327
  end

  test "reads developer types - developer-types-sample.fit" do
    records =
      "developer-types-sample.fit"
      |> read_file()
      |> Decode.decode!()

    assert length(records) == 3455

    %FitDefinition{dev_field_defs: [dev_field | _]} = Enum.at(records, 19)

    assert dev_field.field.name == "Form Power"
    assert dev_field.field.units == "Watts"
    assert dev_field.field.native_field_num == nil
  end

  test "developer fields do not take part in subfield resolution" do
    body =
      IO.iodata_to_binary([
        # developer_data_id (207) definition, local message 0: 1 field (developer_data_index)
        <<0x40, 0, 0, 207::16-little, 1, 3, 1, 2>>,
        # developer_data_id data: developer index 0
        <<0x00, 0>>,
        # field_description (206) definition, local message 1: developer_data_index,
        # field_definition_number, fit_base_type_id
        <<0x41, 0, 0, 206::16-little, 3, 0, 1, 2, 1, 1, 2, 2, 1, 2>>,
        # field_description data: developer 0, field number 0, base type uint8
        <<0x01, 0, 0, 2>>,
        # event (21) definition: data (num 3, uint32) plus dev field num 0 (1 byte, developer 0)
        <<0x62, 0, 0, 21::16-little, 1, 3, 4, 0x86, 1, 0, 1, 0>>,
        # event data: data = 5, dev field = 54 (the ref value of subfield auto_activity_detect_duration)
        <<0x02, 5::32-little, 54>>
      ])

    header = <<14, 16, 100::16-little, byte_size(body)::32-little, ".FIT", 0, 0>>

    {:ok, records} = Decode.decode(header <> body <> <<0, 0>>)

    %FitData{fields: fields} =
      Enum.find(records, &match?(%FitData{def_mesg: %FitDefinition{global_mesg_num: 21}}, &1))

    data = Enum.find(fields, &(&1.field && &1.field.num == 3))

    assert %ExtFit.Types.Field{name: :data} = data.field
  end

  test "an hr event_timestamp array keeps an invalid element as nil" do
    body =
      IO.iodata_to_binary([
        # hr (132) definition, local message 0: timestamp (num 253, uint32),
        # event_timestamp_12 (num 10, 12 bytes), event_timestamp (num 9, 2 x uint32)
        <<0x40, 0, 0, 132::16-little, 3, 253, 4, 0x86, 10, 12, 0x0D, 9, 8, 0x86>>,
        # hr data: timestamp = 1000 (the anchor), event_timestamp_12 without
        # valid components, event_timestamp = [2048, invalid] (2 s, the anchor's event_timestamp)
        <<0x00, 1000::32-little>>,
        :binary.copy(<<0xFF>>, 12),
        <<2048::32-little, 0xFFFFFFFF::32-little>>
      ])

    header = <<14, 16, 100::16-little, byte_size(body)::32-little, ".FIT", 0, 0>>

    {:ok, records} = Decode.decode(header <> body <> <<0, 0>>)

    [hr] = Record.records_by_message(records, :hr)

    # event_timestamp_12 present sends the record through DefaultProcessor's hr branch.
    assert [%{raw_value: nil}] = Record.fields_by_name(hr, :event_timestamp_12)
    assert [%{value: [1000.0, nil]}] = Record.fields_by_name(hr, :event_timestamp)
  end

  describe "a big-endian component source decodes like little-endian" do
    test "record compressed_speed_distance (byte[3])" do
      [le, be] =
        for endian <- [:little, :big] do
          [record] = decode_message(endian, 20, [{8, 3, 0x0D}], pack_bits([355, 291], 12))
          field_data_values(record)
        end

      assert le == be
      assert {:speed, 3.55} in be
      assert {:distance, 18.1875} in be
    end

    test "hr event_timestamp_12 (byte[12])" do
      # 12-bit accumulated timestamps in 1/1024 s rolling over: 1..8 s after the hr start
      raws = [1024, 2048, 3072, 0, 1024, 2048, 3072, 0]

      [le, be] =
        for endian <- [:little, :big] do
          [hr] =
            decode_message(endian, 132, [{253, 4, 0x86}, {10, 12, 0x0D}], [
              uint(1000, 32, endian),
              pack_bits(raws, 12)
            ])

          field_data_values(hr)
        end

      assert le == be

      assert Keyword.get_values(be, :event_timestamp) ==
               for(s <- 1..8, do: DateTime.shift(~U[1989-12-31 00:16:40.000000Z], second: s))
    end

    test "raw_bbi data (uint16[2])" do
      # time 200 with a zero high byte, then time 1000 with quality (bit 14) set
      [le, be] =
        for endian <- [:little, :big] do
          [raw_bbi] =
            decode_message(endian, 372, [{1, 4, 0x84}], [uint(200, 16, endian), uint(16_384 + 1000, 16, endian)])

          field_data_values(raw_bbi)
        end

      assert le == be

      assert be |> Keyword.take([:time, :quality, :gap]) |> Enum.take(6) ==
               [time: 200, quality: 0, gap: 0, time: 1000, quality: 1, gap: 0]
    end
  end

  describe "the components of the resolved subfield expand" do
    # event (21) data (num 3, uint32) holds a subfield per event. The values were read with the FIT SDK's
    # FitCSVTool 21.222 from the same bytes (Data rows of the file with these messages):
    #   event 43 gear_change_data 570496002, rear_gear_num 2, rear_gear 20, front_gear_num 1, front_gear 34
    #   event 33 sport_point 458757, score 5, opponent_score 7
    #   event 75 radar_threat_alert 672727810, radar_threat_level_max 2, radar_threat_count 3,
    #     radar_threat_avg_approach_speed 2.5 m/s, radar_threat_max_approach_speed 4.0 m/s
    #   event 43 data 0xFFFFFFFF: only event, event_type
    #   event 43 gear_change_data 130816, rear_gear_num 0, rear_gear 255, front_gear_num 1, front_gear 0
    @gear_change 2 + 20 * 256 + 1 * 65_536 + 34 * 16_777_216
    @sport_point 5 + 7 * 65_536
    @radar_threat_alert 2 + 3 * 256 + 25 * 65_536 + 40 * 16_777_216
    @mixed_gear_change 0 + 255 * 256 + 1 * 65_536

    @rear_gear_change 43
    @front_gear_change 42
    @sport_point_event 33
    @radar_threat_alert_event 75

    @event_rows [
      {@rear_gear_change, @gear_change},
      {@front_gear_change, @gear_change},
      {@sport_point_event, @sport_point},
      {@radar_threat_alert_event, @radar_threat_alert},
      {@rear_gear_change, 0xFFFFFFFF},
      {@rear_gear_change, @mixed_gear_change}
    ]

    test "gear_change_data expands the four gear fields, for both gear change events" do
      [rear, front | _] = event_records(:little, @event_rows)

      for record <- [rear, front] do
        assert data_values(record) == [
                 gear_change_data: @gear_change,
                 rear_gear_num: 2,
                 rear_gear: 20,
                 front_gear_num: 1,
                 front_gear: 34
               ]
      end
    end

    test "an expanded subfield component is a FieldData of the target field, like an expanded component" do
      [record | _] = event_records(:little, @event_rows)

      assert [%{field: %Types.Subfield{name: :gear_change_data} = subfield} = base, rear_gear_num | _] =
               Enum.drop(record.fields, 2)

      assert %Types.FieldData{
               field_def: ^subfield,
               field: %Types.Field{name: :rear_gear_num, num: 11},
               parent_field: %Types.ComponentField{num: 11},
               raw_value: 2,
               value: 2.0,
               bytes: nil
             } = rear_gear_num

      assert base.bytes == <<@gear_change::32-little>>
    end

    test "sport_point expands score and opponent_score" do
      assert [_, _, sport_point | _] = event_records(:little, @event_rows)

      assert data_values(sport_point) == [sport_point: @sport_point, score: 5, opponent_score: 7]
    end

    test "radar_threat_alert expands the four radar_threat fields with their scale" do
      assert [_, _, _, radar | _] = event_records(:little, @event_rows)

      assert data_values(radar) == [
               radar_threat_alert: @radar_threat_alert,
               radar_threat_level_max: 2,
               radar_threat_count: 3,
               radar_threat_avg_approach_speed: 2.5,
               radar_threat_max_approach_speed: 4.0
             ]

      assert [%{raw_value: 25}, %{raw_value: 40}] = Enum.drop(radar.fields, 5)
    end

    test "an invalid data expands components without values, like an invalid component source" do
      assert [_, _, _, _, invalid, _] = event_records(:little, @event_rows)

      assert data_values(invalid) == [
               gear_change_data: nil,
               rear_gear_num: nil,
               rear_gear: nil,
               front_gear_num: nil,
               front_gear: nil
             ]
    end

    test "an expanded component equal to its target field's invalid value is invalid" do
      assert [_, _, _, _, _, mixed] = event_records(:little, @event_rows)

      # The gear targets are uint8z, so 0 is their invalid value and 255 a valid one.
      assert data_values(mixed) == [
               gear_change_data: @mixed_gear_change,
               rear_gear_num: nil,
               rear_gear: 255.0,
               front_gear_num: 1.0,
               front_gear: nil
             ]

      assert Enum.map(Enum.drop(mixed.fields, 3), & &1.raw_value) == [nil, 255, 1, nil]
    end

    test "an expanded component is compared with its target field's invalid value after scaling" do
      # radar_threat_max_approach_speed is a uint8 (invalid 0xFF) with scale 10: 255 / 10 * 10 is invalid, 254 is not.
      rows = [
        {@radar_threat_alert_event, 2 + 3 * 256 + 25 * 65_536 + 255 * 16_777_216},
        {@radar_threat_alert_event, 2 + 3 * 256 + 25 * 65_536 + 254 * 16_777_216}
      ]

      assert [invalid, valid] = event_records(:little, rows)

      assert [%{raw_value: nil, value: nil}] = Enum.take(invalid.fields, -1)
      assert [%{raw_value: 254, value: 25.4}] = Enum.take(valid.fields, -1)
    end

    test "a data resolved from an expanded data16 does not expand its components again" do
      for endian <- [:little, :big] do
        assert {:ok, records} = Decode.decode(data16_event_file(endian, @rear_gear_change, 0x1402))
        assert [record] = Enum.filter(records, &match?(%FitData{}, &1))

        assert Enum.map(field_data_values(record), &elem(&1, 0)) ==
                 [:event, :event_type, :data16, :gear_change_data]
      end
    end

    test "expand_components: false leaves the subfield alone" do
      for record <- event_records(:little, @event_rows, expand_components: false) do
        assert [{name, _}] = data_values(record)
        assert name in [:gear_change_data, :sport_point, :radar_threat_alert]
      end
    end

    test "a big-endian message expands like a little-endian one" do
      assert :big |> event_records(@event_rows) |> Enum.map(&field_data_values/1) ==
               :little |> event_records(@event_rows) |> Enum.map(&field_data_values/1)
    end

    test "decoded records encode back to the input bytes" do
      for endian <- [:little, :big], opts <- [[], [expand_components: false]] do
        input = event_file(endian, @event_rows)

        assert {:ok, records} = Decode.decode(input, opts)
        assert ExtFit.Encode.encode(records) == {:ok, input}
      end
    end
  end

  describe "an expanded component has the units of its target field, as FitCSVTool prints them" do
    test "radar_threat_*_approach_speed are in m/s" do
      assert [_, _, _, radar | _] = event_records(:little, @event_rows)

      assert Keyword.take(units(radar), [:radar_threat_avg_approach_speed, :radar_threat_max_approach_speed]) == [
               radar_threat_avg_approach_speed: "m/s",
               radar_threat_max_approach_speed: "m/s"
             ]
    end

    test "hr event_timestamp from event_timestamp_12 is in s, without processors" do
      [hr] =
        decode_message(
          :little,
          132,
          [{253, 4, 0x86}, {10, 12, 0x0D}],
          [uint(1000, 32, :little), pack_bits([1024, 2048, 3072, 0, 1024, 2048, 3072, 0], 12)],
          processors: []
        )

      # the profile lists "s" once for the ten components, so only the first one has units of its own
      assert hr |> units() |> Keyword.get_values(:event_timestamp) == List.duplicate("s", 8)
    end

    test "a component's own, different units are not used: respiration_rate (s) to enhanced_respiration_rate" do
      [record] = decode_message(:little, 20, [{99, 1, 0x02}], <<16>>)

      assert Keyword.fetch!(units(record), :respiration_rate) == "s"
      assert Keyword.fetch!(units(record), :enhanced_respiration_rate) == "Breaths/min"
    end

    test "raw_bbi time is in ms" do
      [raw_bbi] = decode_message(:little, 372, [{1, 4, 0x84}], [uint(200, 16, :little), uint(1000, 16, :little)])

      assert raw_bbi |> units() |> Keyword.fetch!(:time) == "ms"
    end
  end

  test "hr event_timestamp_12 continues from the event_timestamp read before it - garmin-fr935-cr.fit" do
    [hr | _] =
      "garmin-fr935-cr.fit"
      |> read_file()
      |> Decode.decode!()
      |> Record.records_by_message(:hr)
      |> Enum.filter(&(Record.fields_by_name(&1, :event_timestamp_12) != []))

    # CSV line 12793, after the hr message of line 12792 with event_timestamp 2224909.884765625 s
    assert Enum.map(Record.fields_by_name(hr, :event_timestamp), fn field -> field.raw_value / 1024 end) == [
             2_224_910.171875,
             2_224_911.158203125,
             2_224_912.220703125,
             2_224_913.0419921875,
             2_224_913.7802734375,
             2_224_914.5126953125,
             2_224_915.34765625,
             2_224_915.7939453125
           ]
  end

  describe "an accumulated component continues from the field's own value" do
    # record distance (num 5, uint32, 1/100 m) and compressed_speed_distance (num 8, byte[3]) with
    # a 12-bit distance component accumulated in 1/16 m. The distance read seeds the accumulator,
    # converted to 1/16 m and truncated when a valid field read before it in the message holds that
    # component, raw otherwise (Java Decode.java:941-954).
    @distance {5, 4, 0x86}
    @compressed_speed_distance {8, 3, 0x0D}

    test "a distance in an earlier message seeds it raw" do
      # 10050 = 2 * 4096 + 1858, the component's 1000 < 1858 wraps: 3 * 4096 + 1000 = 13288
      records =
        decode_messages(:little, 20, [
          {[@distance], uint(10_050, 32, :little)},
          {[@compressed_speed_distance], pack_bits([355, 1000], 12)}
        ])

      assert distances(records) == [[100.5], [830.5]]
    end

    test "a distance after the compressed field seeds it converted before the component expands" do
      # trunc(100066 / 100 * 16) = trunc(16010.56) = 16010 = 3 * 4096 + 3722
      [record] =
        decode_message(:little, 20, [@compressed_speed_distance, @distance], [
          pack_bits([355, 3722], 12),
          uint(100_066, 32, :little)
        ])

      assert distances(record) == [1000.625, 1000.66]
    end

    test "a float32 distance doesn't seed it" do
      records =
        decode_messages(:little, 20, [
          {[{5, 4, 0x88}], <<10_050.0::float-32-little>>},
          {[@compressed_speed_distance], pack_bits([355, 1000], 12)}
        ])

      assert distances(records) == [[100.5], [62.5]]
    end

    test "a distance before the compressed field seeds it raw" do
      # 100066 = 24 * 4096 + 1762, the component's 3722 >= 1762: 24 * 4096 + 3722 = 102026
      [record] =
        decode_message(:little, 20, [@distance, @compressed_speed_distance], [
          uint(100_066, 32, :little),
          pack_bits([355, 3722], 12)
        ])

      assert distances(record) == [1000.66, 6376.625]
    end

    test "a distance after an all-invalid compressed field seeds it raw" do
      records =
        decode_messages(:little, 20, [
          {[@compressed_speed_distance, @distance], [:binary.copy(<<0xFF>>, 3), uint(100_066, 32, :little)]},
          {[@compressed_speed_distance], pack_bits([355, 3722], 12)}
        ])

      assert distances(records) == [[nil, 1000.66], [6376.625]]
    end

    test "an event_timestamp array seeds it with its last valid element" do
      # 2048 seeds, the first 12-bit 1024 < 2048 wraps: 4096 + 1024 = 5120
      records =
        decode_messages(:little, 132, [
          {[{253, 4, 0x86}, {9, 12, 0x86}],
           [uint(1000, 32, :little), uint(1024, 32, :little), uint(2048, 32, :little), <<0xFFFFFFFF::32>>]},
          {[{253, 4, 0x86}, {10, 12, 0x0D}],
           [uint(1000, 32, :little), pack_bits([1024, 2048, 3072, 0, 1024, 2048, 3072, 0], 12)]}
        ])

      assert [[1024, 2048, nil] | _] =
               records |> Enum.at(0) |> Record.fields_by_name(:event_timestamp) |> Enum.map(& &1.raw_value)

      assert [5120 | _] =
               records |> Enum.at(1) |> Record.fields_by_name(:event_timestamp) |> Enum.map(& &1.raw_value)
    end
  end

  test "subfields keep the profile order - WorkoutRepeatGreaterThanStep.fit" do
    records = "WorkoutRepeatGreaterThanStep.fit" |> read_file() |> Decode.decode!()

    # step 3 matches both repeat_hr (duration_type) and target_hr_zone (target_type): the first
    # subfield in profile order wins, as in the FIT SDK
    step =
      for %FitData{def_mesg: %FitDefinition{global_mesg_num: 27}} = record <- records,
          values = field_data_values(record),
          {:wkt_step_name, "Rep"} in values,
          do: values

    assert [
             [
               message_index: 3,
               wkt_step_name: "Rep",
               # repeat_until_hr_greater_than
               duration_type: 11,
               duration_step: 1,
               # heart_rate
               target_type: 1,
               target_hr_zone: 80,
               intensity: 0
             ]
           ] = step

    %{fields: %{target_value: target_value}} = Messages.by_name(:workout_step)

    assert [:target_speed_zone, :target_hr_zone | _] = Enum.map(target_value.subfields, & &1.name)

    %{fields: %{total_cycles: total_cycles}} = Messages.by_name(:session)

    assert [:total_reps | _] = Enum.map(total_cycles.subfields, & &1.name)
  end

  test "reads invalid strava product strava-android-app-201.10-b1218918.fit file" do
    {:error, message, records, rest} =
      "strava-android-app-201.10-b1218918.fit"
      |> read_file()
      |> Decode.decode()

    assert message == "Missing mesg num: 11"
    assert byte_size(rest) == 70_762
    assert length(records) == 503

    assert field_data_values(Enum.slice(records, 2..2)) == [
             [
               {:manufacturer, 265},
               {:product, 102},
               {:type, 4},
               {:time_created, ~U[2021-09-27 15:13:02Z]}
             ]
           ]
  end

  for filename <- @invalid_files do
    test "invalid/#{filename} decodes to its pinned outcome" do
      filename = unquote(filename)

      assert Map.has_key?(@invalid_outcomes, filename), "add invalid/#{filename} to @invalid_outcomes"
      assert decode_outcome(read_file("invalid/" <> filename)) == @invalid_outcomes[filename]
    end
  end

  test "invalid outcome entries name a file in invalid/" do
    assert Map.keys(@invalid_outcomes) -- @invalid_files == []
  end

  for filename <- @fit_files -- Map.keys(@invariants_skipped) do
    test "#{filename} decodes from header to crc with contiguous chunks under every option set" do
      file = read_file(unquote(filename))

      for opts <- [[], [expand_components: false], [processors: []]] do
        records = ok_records(unquote(filename), opts, Decode.decode(file, opts))

        assert %FitHeader{} = hd(records), "#{unquote(filename)} with #{inspect(opts)}: no header first"
        assert %FitCrc{} = List.last(records), "#{unquote(filename)} with #{inspect(opts)}: no crc last"
        assert chunk_gaps(records, file) == [], "#{unquote(filename)} with #{inspect(opts)}: chunk gaps"
      end
    end
  end

  test "invariant skip entries name a fixture that still fails to decode" do
    stale =
      for filename <- Map.keys(@invariants_skipped),
          filename not in @fit_files or match?({:ok, _}, filename |> read_file() |> Decode.decode()),
          do: filename

    assert stale == []
  end

  test "match values for GPS" do
    records =
      "2023-06-04-garmin-955-running.fit"
      |> read_file()
      |> Decode.decode!()

    assert length(records) == 16_478

    %FitData{fields: fields} = Enum.at(records, 606)

    result =
      fields
      |> Enum.map(&{Field.name(&1), &1.value || &1.raw_value})
      |> Enum.sort_by(&elem(&1, 0))

    assert result == [
             {:accumulated_power, 57_288},
             {:activity_type, 1},
             {:cadence, 92},
             {:cycle_length16, 0.0},
             {:distance, 611.89},
             {:enhanced_altitude, 175.20000000000005},
             {:enhanced_speed, 3.723},
             {:fractional_cadence, 0.0},
             {:heart_rate, 147},
             {:position_lat, 50.2264201361686},
             {:position_long, 9.350256649777293},
             {:power, 300},
             {:stance_time, 227.0},
             {:stance_time_balance, nil},
             {:stance_time_percent, nil},
             {:step_length, 1214.0},
             {:temperature, 33},
             {:timestamp, ~U[2023-06-04 13:33:15Z]},
             {:vertical_oscillation, 87.3},
             {:vertical_ratio, 7.19},
             {"unknown_107", 1},
             {"unknown_134", nil},
             {"unknown_135", 1},
             {"unknown_136", 147},
             {"unknown_137", 61},
             {"unknown_138", 59},
             {"unknown_140", 3504}
           ]
  end

  describe "fields without a profile definition" do
    test "an undocumented field of a documented message has its raw value, and no value" do
      records = "2023-06-04-garmin-955-running.fit" |> read_file() |> Decode.decode!()
      %FitData{fields: fields} = Enum.at(records, 606)

      unknown = for %{field: nil} = fd <- fields, do: {fd.field_def.num, fd.raw_value, fd.value}

      assert Enum.sort(unknown) == [
               {107, 1, nil},
               {134, nil, nil},
               {135, 1, nil},
               {136, 147, nil},
               {137, 61, nil},
               {138, 59, nil},
               {140, 3504, nil}
             ]
    end

    for endian <- [:little, :big] do
      test "every field of an unknown message has its raw value, read by its base type, in #{endian} endian" do
        endian = unquote(endian)

        [record] =
          decode_message(
            endian,
            65_000,
            [{0, 1, 0x02}, {1, 2, 0x84}, {2, 4, 0x85}, {3, 1, 0x02}, {4, 3, 0x02}, {5, 4, 0x07}],
            [
              7,
              uint(513, 16, endian),
              sint(-5, 32, endian),
              0xFF,
              <<1, 2, 0xFF>>,
              <<"ab", 0, 0>>
            ]
          )

        assert record.def_mesg.mesg_type == nil
        assert Enum.map(record.fields, & &1.value) == List.duplicate(nil, 6)
        assert Enum.map(record.fields, & &1.raw_value) == [7, 513, -5, nil, [1, 2, nil], "ab"]
      end
    end

    test "an unknown field whose size is no multiple of its base type is read as bytes" do
      [record] =
        decode_message(:little, 65_000, [{0, 3, 0x84}, {1, 3, 0x84}], [<<1, 2, 3>>, <<0xFF, 0xFF, 0xFF>>])

      assert Enum.map(record.fields, & &1.raw_value) == [[1, 2, 3], nil]
    end

    for endian <- [:little, :big] do
      test "an unknown message encodes to the bytes it was decoded from, from raw values alone, in #{endian} endian" do
        endian = unquote(endian)

        input =
          fit_file([
            unknown_definition(endian, 65_000),
            [0x00, 7, uint(513, 16, endian), sint(-5, 32, endian)]
          ])

        assert {:ok, records} = Decode.decode(input)
        assert ExtFit.Encode.encode!(records, field_bytes: :ignore) == input
      end
    end

    test "a file with undocumented fields encodes to the bytes it was decoded from, from raw values alone" do
      input = read_file("2023-06-04-garmin-955-running.fit")
      records = Decode.decode!(input)

      assert ExtFit.Encode.encode!(records, field_bytes: :ignore) == input
    end
  end

  test "marks chunks correctly" do
    records =
      "2023-06-04-garmin-955-running.fit"
      |> read_file()
      |> Decode.decode!()

    inital_chunks = records |> Enum.take(10) |> Enum.map(& &1.__chunk__)
    %FitCrc{__chunk__: last_chunk} = List.last(records)

    assert inital_chunks == [
             %Chunk{index: 0, offset: 0, size: 14},
             %Chunk{index: 1, offset: 14, size: 27},
             %Chunk{index: 2, offset: 41, size: 20},
             %Chunk{index: 3, offset: 61, size: 21},
             %Chunk{index: 4, offset: 82, size: 26},
             %Chunk{index: 5, offset: 108, size: 18},
             %Chunk{index: 6, offset: 126, size: 9},
             %Chunk{index: 7, offset: 135, size: 30},
             %Chunk{index: 8, offset: 165, size: 21},
             %Chunk{index: 9, offset: 186, size: 21}
           ]

    assert last_chunk == %Chunk{index: 16_477, offset: 409_415, size: 2}
  end

  test "chunks cover developer-data definitions and point at each record's header byte" do
    file = read_file("20170518-191602-1740899583.fit")
    records = Decode.decode!(file)

    for %{__chunk__: %Chunk{offset: offset}} = record <- records,
        is_struct(record, FitDefinition) or is_struct(record, FitData) do
      assert record_header_matches?(record, :binary.at(file, offset)), "header mismatch at offset #{offset}"
    end

    assert %Chunk{offset: 2130, size: 46} =
             Enum.find_value(records, fn
               %FitDefinition{is_developer_data: true, __chunk__: chunk} -> chunk
               _ -> nil
             end)
  end

  describe "options" do
    test "skips component expansion" do
      filename = "event_timestamp.fit"
      file = read_file(filename)
      {:ok, records} = Decode.decode(file, expand_components: false)

      event_timestamp_values =
        records
        |> Enum.at(-254)
        |> Map.fetch!(:fields)
        |> Enum.map(&{Field.name(&1), &1.value})
        |> Enum.filter(&(elem(&1, 0) == :event_timestamp))

      event_timestamp_12_values =
        records
        |> Enum.at(-254)
        |> Map.fetch!(:fields)
        |> Enum.map(&{Field.name(&1), &1.value})
        |> Enum.filter(&(elem(&1, 0) == :event_timestamp_12))

      assert event_timestamp_values == []

      assert event_timestamp_12_values == [
               {:event_timestamp_12, [136, 231, 149, 50, 155, 208, 222, 110, 10, 106, 98, 66]}
             ]
    end
  end

  describe "equal fields of consecutive data messages of a local message share one term" do
    # record heart_rate (num 3, uint8) and distance (num 5, uint32)
    @hr_distance [{3, 1, 0x02}, {5, 4, 0x86}]

    test "the field equal to the one in the previous message is the same term" do
      [first, second] =
        decode_messages(:little, 20, [
          {@hr_distance, [uint(100, 8, :little), uint(1000, 32, :little)]},
          {@hr_distance, [uint(100, 8, :little), uint(1000, 32, :little)]}
        ])

      assert Enum.map(second.fields, &{Field.name(&1), &1.raw_value}) == [heart_rate: 100, distance: 1000]
      assert first.fields |> Enum.zip(second.fields) |> Enum.all?(fn {a, b} -> :erts_debug.same(a, b) end)
    end

    test "a field that differs is kept as decoded" do
      [first, second] =
        decode_messages(:little, 20, [
          {@hr_distance, [uint(100, 8, :little), uint(1000, 32, :little)]},
          {@hr_distance, [uint(100, 8, :little), uint(2000, 32, :little)]}
        ])

      assert [hr, distance] = second.fields
      assert :erts_debug.same(hr, hd(first.fields))
      assert distance.raw_value == 2000
      refute :erts_debug.same(distance, List.last(first.fields))
    end

    test "a field that is == but not === the previous one is kept as decoded (0.0 and -0.0)" do
      # record flow (num 115, float32)
      [first, second] =
        decode_messages(:little, 20, [
          {[{115, 4, 0x88}], [<<0.0::32-float-little>>]},
          {[{115, 4, 0x88}], [<<-0.0::32-float-little>>]}
        ])

      assert [%{raw_value: a}] = first.fields
      assert [%{raw_value: b} = flow] = second.fields
      assert a === 0.0
      assert b === -0.0
      refute :erts_debug.same(flow, hd(first.fields))
    end

    test "a record after a redefinition of its local message keeps its own fields" do
      [first, second] =
        decode_messages(:little, 20, [
          {[{3, 1, 0x02}], [uint(100, 8, :little)]},
          {[{5, 4, 0x86}, {3, 1, 0x02}], [uint(1000, 32, :little), uint(100, 8, :little)]}
        ])

      assert Enum.map(second.fields, &{Field.name(&1), &1.raw_value}) == [distance: 1000, heart_rate: 100]
      assert [%{raw_value: 100}] = first.fields
    end

    test "a record with fewer fields than the previous one" do
      [first, second] =
        decode_messages(:little, 20, [
          {@hr_distance, [uint(100, 8, :little), uint(1000, 32, :little)]},
          {[{3, 1, 0x02}], [uint(100, 8, :little)]}
        ])

      assert [hr] = second.fields
      assert :erts_debug.same(hr, hd(first.fields))
    end

    test "a record with more fields than the previous one" do
      [first, second] =
        decode_messages(:little, 20, [
          {[{3, 1, 0x02}], [uint(100, 8, :little)]},
          {@hr_distance, [uint(100, 8, :little), uint(1000, 32, :little)]}
        ])

      assert [hr, distance] = second.fields
      assert :erts_debug.same(hr, hd(first.fields))
      assert distance.raw_value == 1000
    end

    test "equal fields of different local messages are not shared" do
      defs = for local <- [0, 1], do: <<0x40 + local, 0, 0, 20::16-little, 1, 3, 1, 0x02>>
      data = for local <- [0, 1], do: <<local, 100>>

      assert [%FitData{fields: [a]}, %FitData{fields: [b]}] =
               [defs, data] |> decode_body() |> Enum.filter(&match?(%FitData{}, &1))

      assert a == b
      refute :erts_debug.same(a, b)
    end
  end

  describe "crc verification" do
    test "only the corrupted fixtures have a CRC that does not match" do
      crcs =
        Enum.flat_map(ExtFit.Fixtures.decoded(), fn %{name: name, records: records} ->
          {_, entries} = Enum.reduce(records, {-1, []}, &collect_crc(&1, &2, name))
          entries
        end)

      assert crcs |> Enum.filter(&(elem(&1, 3) == false)) |> Enum.map(&Tuple.delete_at(&1, 3)) |> Enum.sort() == [
               {"invalid/activity-activity-filecrc.fit", 1, :file},
               {"invalid/activity-filecrc.fit", 0, :file}
             ]

      assert Enum.count(crcs, &(elem(&1, 2) == :file and elem(&1, 3) == true)) == 47
      assert Enum.any?(crcs, &(elem(&1, 2) == :header and elem(&1, 3) == true))
    end

    test "verify_crc: false leaves every matched nil" do
      {:ok, records} = "DeveloperData.fit" |> read_file() |> Decode.decode(verify_crc: false)

      assert %FitHeader{crc: %FitCrc{crc: 53_438, matched: nil}} = hd(records)
      assert %FitCrc{matched: nil} = List.last(records)
    end

    test "a stored file CRC of 0x0000 is verified like any other value" do
      file = read_file("WeightScaleSingleUser.fit")
      zeroed = binary_part(file, 0, byte_size(file) - 2) <> <<0, 0>>

      {:ok, records} = Decode.decode(zeroed)

      assert %FitCrc{crc: nil, matched: false} = List.last(records)
    end

    test "a corrupted file CRC does not match" do
      file = read_file("WeightScaleSingleUser.fit")
      body_size = byte_size(file) - 2
      <<body::binary-size(^body_size), crc::16-little>> = file
      corrupted = body <> <<Bitwise.bxor(crc, 1)::16-little>>

      {:ok, records} = Decode.decode(corrupted)

      assert %FitCrc{matched: false} = List.last(records)
    end

    test "every file of a chained binary is verified against its own bytes" do
      file = read_file("DeveloperData.fit")

      {:ok, records} = Decode.decode(file <> file)

      assert [true, true] = for(%FitHeader{crc: %FitCrc{matched: matched}} <- records, do: matched)
      assert [true, true] = for(%FitCrc{matched: matched} <- records, do: matched)
    end

    test "a corrupted header CRC does not match" do
      file = read_file("DeveloperData.fit")
      <<prefix::binary-size(12), crc::16-little, rest::binary>> = file
      corrupted = <<prefix::binary, Bitwise.bxor(crc, 1)::16-little, rest::binary>>

      {:ok, records} = Decode.decode(corrupted)

      assert %FitHeader{crc: %FitCrc{crc: crc_value, matched: false}} = hd(records)
      assert crc_value == Bitwise.bxor(crc, 1)
      # the trailing CRC covers the header too, so the corrupted byte breaks it as well
      assert %FitCrc{matched: false} = List.last(records)
    end
  end

  defp collect_crc(%FitHeader{crc: crc}, {index, entries}, name) do
    {index + 1, [{name, index + 1, :header, crc && crc.matched} | entries]}
  end

  defp collect_crc(%FitCrc{matched: matched}, {index, entries}, name) do
    {index, [{name, index, :file, matched} | entries]}
  end

  defp collect_crc(_record, acc, _name), do: acc

  defp read_file(name) do
    path = Path.join(@files, name)
    {:ok, file} = File.open(path, [:binary, :read])
    data = IO.binread(file, :eof)
    File.close(file)

    data
  end

  defp decode_outcome(data) do
    case Decode.decode(data) do
      {:ok, records} -> {:ok, length(records), for(%FitCrc{} = crc <- records, do: {crc.crc, crc.matched})}
      {:error, message, records, rest} -> {:error, message, length(records), byte_size(rest)}
    end
  end

  defp ok_records(_filename, _opts, {:ok, records}), do: records

  defp ok_records(filename, opts, {:error, message, _records, _rest}),
    do: flunk("#{filename} with #{inspect(opts)} failed to decode: #{message}")

  # {end, next start} for every chunk boundary that isn't shared: the first chunk starts at 0, each
  # next one where the previous one ends, and the last one ends at the end of the file.
  defp chunk_gaps(records, file) do
    chunks = Enum.map(records, & &1.__chunk__)
    ends = [0 | Enum.map(chunks, &(&1.offset + &1.size))]
    starts = Enum.map(chunks, & &1.offset) ++ [byte_size(file)]

    for {chunk_end, next_start} <- Enum.zip(ends, starts), chunk_end != next_start, do: {chunk_end, next_start}
  end

  defp record_header_matches?(%FitDefinition{} = definition, byte) do
    dev_flag = if definition.is_developer_data, do: 1, else: 0
    <<0::1, 1::1, dev_flag::1, 0::1, definition.local_mesg_num::4>> == <<byte>>
  end

  defp record_header_matches?(%FitData{local_mesg_num: local_mesg_num}, byte) do
    case <<byte>> do
      <<0::1, 0::1, _::1, 0::1, ^local_mesg_num::4>> -> true
      <<1::1, ^local_mesg_num::2, _::5>> -> true
      _ -> false
    end
  end

  defp field_data_values(records) when is_list(records) do
    Enum.map(records, &field_data_values/1)
  end

  defp field_data_values(%{fields: fields}) do
    Enum.map(fields, &{Field.name(&1), &1.value})
  end

  defp field_data_values(%{field_defs: defs, dev_field_defs: dev_field_defs}),
    do: Enum.map(defs ++ dev_field_defs, &{Field.name(&1), to_string(div(&1.size, &1.base_type.size))})

  defp field_data_values(%{crc: crc}), do: %{crc: crc}

  # Decodes one definition and one data message of `global_mesg_num` in `endian` architecture and
  # returns the data records. `field_defs` are `{num, size, base_type}`, `data` the encoded values.
  defp decode_message(endian, global_mesg_num, field_defs, data, opts \\ []),
    do: decode_messages(endian, global_mesg_num, [{field_defs, data}], opts)

  # Decodes data messages of `global_mesg_num` in `endian` architecture, each `{field_defs, data}`
  # after its own definition of local message 0, and returns the data records.
  defp decode_messages(endian, global_mesg_num, messages, opts \\ []) do
    {arch, mesg_num} =
      case endian do
        :little -> {0, <<global_mesg_num::16-little>>}
        :big -> {1, <<global_mesg_num::16-big>>}
      end

    body =
      for {field_defs, data} <- messages do
        defs = for {num, size, base_type} <- field_defs, into: <<>>, do: <<num, size, base_type>>
        [<<0x40, 0, arch>>, mesg_num, length(field_defs), defs, 0x00, data]
      end

    body
    |> decode_body(opts)
    |> Enum.filter(&match?(%FitData{}, &1))
  end

  # Decodes the concatenated `messages` (definitions and data) as a FIT file body.
  defp decode_body(messages, opts \\ []) do
    {:ok, records} = messages |> fit_file() |> Decode.decode(opts)

    records
  end

  # The definition of local message 0 with a uint8, a uint16 and a sint32 field.
  defp unknown_definition(endian, global_mesg_num) do
    {arch, mesg_num} =
      case endian do
        :little -> {0, <<global_mesg_num::16-little>>}
        :big -> {1, <<global_mesg_num::16-big>>}
      end

    [<<0x40, 0, arch>>, mesg_num, 3, <<0, 1, 0x02, 1, 2, 0x84, 2, 4, 0x85>>]
  end

  defp fit_file(messages) do
    body = IO.iodata_to_binary(messages)
    header = <<14, 16, 100::16-little, byte_size(body)::32-little, ".FIT", 0, 0>>

    header <> body <> <<0, 0>>
  end

  defp hr_event_timestamps(records) do
    records
    |> Record.records_by_message(:hr)
    |> Enum.flat_map(&Record.fields_by_name(&1, :event_timestamp))
    |> Enum.flat_map(&List.wrap(&1.value))
  end

  defp uint(value, bits, :little), do: <<value::size(bits)-little>>
  defp uint(value, bits, :big), do: <<value::size(bits)-big>>

  defp sint(value, bits, :little), do: <<value::size(bits)-little-signed>>
  defp sint(value, bits, :big), do: <<value::size(bits)-big-signed>>

  # Packs `values` of `bits` bits each into the little-endian bit stream FIT components are read from.
  defp pack_bits(values, bits) do
    stream = values |> Enum.with_index() |> Enum.reduce(0, fn {v, i}, acc -> acc + Bitwise.bsl(v, bits * i) end)
    <<stream::size(length(values) * bits)-little>>
  end

  # The fields after event and event_type: the resolved subfield and its expanded components.
  defp data_values(record), do: record |> field_data_values() |> Enum.drop(2)

  defp units(record), do: Enum.map(record.fields, &{Field.name(&1), &1.units})

  defp event_records(endian, rows, opts \\ []) do
    {:ok, records} = Decode.decode(event_file(endian, rows), opts)

    Enum.filter(records, &match?(%FitData{}, &1))
  end

  # A FIT file with one event definition (event, event_type, data) and a data message per
  # `{event, data}` row.
  defp event_file(endian, rows) do
    event_fit(endian, <<3, 0, 1, 0, 1, 1, 0, 3, 4, 0x86>>, for({event, data} <- rows, do: {event, data, 32}))
  end

  # A FIT file with an event definition (event, event_type, data16) and one data message of `event`
  # holding `data16`.
  defp data16_event_file(endian, event, data16) do
    event_fit(endian, <<3, 0, 1, 0, 1, 1, 0, 2, 2, 0x84>>, [{event, data16, 16}])
  end

  # `definition` is the field count and the field definitions; each row is `{event, data, bits}`.
  defp event_fit(endian, definition, rows) do
    {arch, mesg_num} =
      case endian do
        :little -> {0, <<21::16-little>>}
        :big -> {1, <<21::16-big>>}
      end

    body =
      IO.iodata_to_binary([
        [<<0x40, 0, arch>>, mesg_num, definition]
        | for({event, data, bits} <- rows, do: [<<0x00, event, 3>>, uint(data, bits, endian)])
      ])

    <<14, 16, 100::16-little, byte_size(body)::32-little, ".FIT", 0, 0>> <> body <> <<0, 0>>
  end

  defp distances(records) when is_list(records), do: Enum.map(records, &distances/1)
  defp distances(record), do: record |> Record.fields_by_name(:distance) |> Enum.map(& &1.value)
end
