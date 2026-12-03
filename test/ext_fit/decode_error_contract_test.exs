defmodule ExtFit.DecodeErrorContractTest do
  use ExUnit.Case, async: true

  alias ExtFit.ByteDiff
  alias ExtFit.Decode
  alias ExtFit.Encode
  alias ExtFit.Record.FitDefinition
  alias ExtFit.Record.FitHeader

  @files ExtFit.Fixtures.dir()

  # A little-endian definition of local message 0 with one uint32 field.
  @one_field_definition <<0x40, 0, 0, 0::16, 1, 0, 4, 0x86>>

  @error_fixtures Enum.map(ExtFit.Fixtures.invalid(), &Path.join("invalid", &1)) ++
                    ["strava-android-app-201.10-b1218918.fit"]

  for name <- @error_fixtures do
    test "#{name} keeps encode!(records) <> rest == input when it returns an error" do
      input = File.read!(Path.join(@files, unquote(name)))

      case Decode.decode(input) do
        {:ok, _records} -> :ok
        {:error, _reason, records, rest} -> assert_contract(input, records, rest)
      end
    end
  end

  describe "synthetic truncation of Activity.fit" do
    setup do
      input = File.read!(Path.join(@files, "Activity.fit"))
      {:ok, records} = Decode.decode(input)
      last_data = records |> Enum.drop(-1) |> List.last()

      %{input: input, body_end: last_data.__chunk__.offset + last_data.__chunk__.size}
    end

    test "cut at the end of the body, before the CRC", %{input: input, body_end: body_end} do
      truncated = binary_part(input, 0, body_end)

      assert {:error, _reason, records, rest} = Decode.decode(truncated)
      assert length(records) == 33
      assert rest == <<>>
      assert_contract(truncated, records, rest)
    end

    test "an undefined local message in the last record keeps the bytes past the body in rest", %{input: input} do
      # The record header at 751 becomes a data message of local message 15, which nothing defines.
      corrupted = binary_part(input, 0, 751) <> <<0x0F>> <> binary_part(input, 752, byte_size(input) - 752)

      assert {:error, "Missing mesg num: 15", records, rest} = Decode.decode(corrupted)
      assert length(records) == 32
      assert byte_size(rest) == 18 + 2
      assert_contract(corrupted, records, rest)
    end

    test "cut inside the last data record", %{input: input, body_end: body_end} do
      truncated = binary_part(input, 0, body_end - 1)

      assert {:error, _reason, records, rest} = Decode.decode(truncated)
      assert length(records) == 32
      assert byte_size(rest) == 17
      assert_contract(truncated, records, rest)
    end
  end

  test "a header with the high bits of profile_ver and body_size set decodes unsigned" do
    input = <<12, 16, 0xFFFF::little-16, 0x80000000::little-32, ".FIT">>

    assert {:error, _reason, [%FitHeader{} = header], <<>>} = Decode.decode(input)
    assert header.profile_ver == 65_535
    assert header.body_size == 0x80000000
    assert Encode.encode!([header]) == input
  end

  describe "framing errors keep the input from the failing frame in rest" do
    test "empty input" do
      assert {:error, "Not enough bytes for a FIT header", [], <<>>} = Decode.decode(<<>>)
    end

    test "a file CRC cut to one byte keeps that byte in rest" do
      input = framed(@one_field_definition) <> <<0xAB>>

      assert {:error, "Mismatch to read fit CRC", [%FitHeader{}, %FitDefinition{}] = records, <<0xAB>>} =
               Decode.decode(input)

      assert_contract(input, records, <<0xAB>>)
    end

    test "fewer than 12 bytes for a header" do
      input = <<12, 16, 0, 0, 0, 0, 0, 0, 0, 0, 0>>

      assert {:error, "Not enough bytes for a FIT header", [], ^input} = Decode.decode(input)
    end

    for header_size <- [11, 13] do
      test "header size #{header_size}" do
        input = <<unquote(header_size), 16, 0::16, 0::little-32, ".FIT">>

        message = "Invalid header size: #{unquote(header_size)}"

        assert {:error, ^message, [], ^input} = Decode.decode(input)
      end
    end

    test "fewer bytes than the header size" do
      input = <<14, 16, 0::16, 0::little-32, ".FIT", 0>>

      assert {:error, "Not enough bytes for header size 14", [], ^input} = Decode.decode(input)
    end

    test "a later sub-file with another type frame keeps the sub-file in rest" do
      activity = File.read!(Path.join(@files, "Activity.fit"))
      second = <<12, 16, 0::16, 0::little-32, ".GIT">>
      input = activity <> second

      assert {:error, "Invalid type frame: \".GIT\"", records, ^second} = Decode.decode(input)
      assert Encode.encode!(records) == activity
    end

    test "the first sub-file keeps a lenient type frame" do
      input = <<12, 16, 0::16, 0::little-32, ".GIT">>

      assert {:error, "Mismatch to read fit CRC", [%FitHeader{type_frame: ".GIT"}], <<>>} = Decode.decode(input)
    end

    test "an architecture other than 0 and 1" do
      input = framed(<<0x40, 0, 2, 0::16, 0>>)

      assert {:error, "Invalid architecture: 2", [%FitHeader{}], body} = Decode.decode(input)
      assert body == <<0x40, 0, 2, 0::16, 0>>
    end

    test "a definition cut inside its field definitions" do
      body = <<0x40, 0, 0, 0::16, 2, 0, 4, 0x86>>
      input = framed(body)

      assert {:error, "couldn't read definition", [%FitHeader{}], ^body} = Decode.decode(input)
    end

    test "a developer definition without its developer field count" do
      body = <<0x60, 0, 0, 0::16, 0>>
      input = framed(body)

      assert {:error, "couldn't read definition", [%FitHeader{}], ^body} = Decode.decode(input)
    end

    test "a developer definition cut inside its developer field definitions" do
      body = <<0x60, 0, 0, 0::16, 0, 1, 0, 1>>
      input = framed(body)

      assert {:error, "couldn't read definition", [%FitHeader{}], ^body} = Decode.decode(input)
    end

    test "a definition with a non-zero reserved byte" do
      body = <<0x40, 1, 0, 0::16, 0>>

      input = framed(body)

      assert {:error, "Invalid reserved byte: 1", [%FitHeader{}] = records, ^body} = Decode.decode(input)
      assert_contract(input, records, body)
    end

    for {label, body} <- [
          {"a definition", @one_field_definition},
          {"a developer definition", <<0x60, 0, 0, 0::16, 0, 0>>}
        ] do
      test "#{label} ending exactly at the end of the body is read" do
        body = unquote(body)
        input = framed(body)

        assert {:error, "Mismatch to read fit CRC", [%FitHeader{}, %FitDefinition{}] = records, <<>>} =
                 Decode.decode(input)

        assert %FitDefinition{__chunk__: %{offset: 12, size: size}} = List.last(records)
        assert size == byte_size(body)
        assert_contract(input, records, <<>>)
      end
    end

    test "a data message cut inside its fields" do
      definition = @one_field_definition
      data = <<0x00, 1, 2>>

      assert {:error, "Truncated data message, local mesg num: 0", [%FitHeader{}, %FitDefinition{}], ^data} =
               Decode.decode(framed(definition <> data))
    end

    test "a compressed timestamp data message cut inside its fields" do
      definition = @one_field_definition
      data = <<0x80, 1, 2>>

      assert {:error, "Truncated data message, local mesg num: 0", [%FitHeader{}, %FitDefinition{}], ^data} =
               Decode.decode(framed(definition <> data))
    end
  end

  describe "developer fields without a field description are skipped like the FIT SDK does" do
    # developer_data_id (207) and field_description (206) declaring field 1 of developer data index 0
    # as a uint8, then a record (20) definition with heart_rate and two developer fields.
    @developer_data_id <<0x41, 0, 0, 207::little-16, 1, 3, 1, 2>>
    @field_description <<0x42, 0, 0, 206::little-16, 3, 0, 1, 2, 1, 1, 2, 2, 1, 2>>
    @declared_ids @developer_data_id <> <<0x01, 0>> <> @field_description <> <<0x02, 0, 1, 2>>

    test "a developer index nothing declared decodes as unknown fields that keep their bytes" do
      body =
        <<0x60, 0, 0, 20::little-16, 1, 3, 1, 2, 2, 9, 2, 5, 1, 1, 5>> <>
          <<0x00, 60, 0xAA, 0xBB, 7>> <> <<0x00, 61, 0xCC, 0xDD, 8>>

      assert {:ok, records} = Decode.decode(with_crc(body))
      assert [%{fields: [heart_rate, first_unknown, second_unknown]}, %{fields: [_, third, fourth]}] = data(records)

      assert heart_rate.raw_value == 60
      assert {first_unknown.field, first_unknown.raw_value, first_unknown.bytes} == {nil, nil, <<0xAA, 0xBB>>}
      assert {second_unknown.field, second_unknown.raw_value, second_unknown.bytes} == {nil, nil, <<7>>}
      assert {third.bytes, fourth.bytes} == {<<0xCC, 0xDD>>, <<8>>}
      assert ExtFit.Field.name(first_unknown) == "unknown_9"
      assert first_unknown.field_def.base_type.name == :byte
      assert Encode.encode(records) == {:ok, with_crc(body)}
    end

    test "a declared developer index with an unknown field number keeps the following field aligned" do
      body =
        @declared_ids <>
          <<0x60, 0, 0, 20::little-16, 1, 3, 1, 2, 2, 9, 2, 0, 1, 1, 0>> <> <<0x00, 60, 0xAA, 0xBB, 7>>

      assert {:ok, records} = Decode.decode(with_crc(body))
      assert [%{fields: [_, unknown, declared]}] = Enum.filter(data(records), &(&1.local_mesg_num == 0))

      assert {unknown.field, unknown.raw_value, unknown.bytes} == {nil, nil, <<0xAA, 0xBB>>}
      assert unknown.field_def.base_type.name == :byte
      assert {declared.raw_value, declared.bytes} == {7, <<7>>}
      assert Encode.encode(records) == {:ok, with_crc(body)}
    end

    # developer_data_id with only developer_id, field_description with only field_definition_number,
    # and a developer_data_index of 0xFF (invalid).
    for {label, definition, data_body} <- [
          {"a developer_data_id without developer_data_index", <<0x40, 0, 0, 207::little-16, 1, 0, 1, 2>>,
           <<0x00, 1>>},
          {"a field_description without developer_data_index", <<0x40, 0, 0, 206::little-16, 1, 1, 1, 2>>,
           <<0x00, 1>>},
          {"a developer_data_id with an invalid developer_data_index", <<0x40, 0, 0, 207::little-16, 1, 3, 1, 2>>,
           <<0x00, 0xFF>>},
          {"a field_description with an invalid developer_data_index", <<0x40, 0, 0, 206::little-16, 1, 0, 1, 2>>,
           <<0x00, 0xFF>>}
        ] do
      test "#{label} is skipped" do
        body = unquote(definition) <> unquote(data_body)

        assert {:ok, records} = Decode.decode(with_crc(body))
        assert length(data(records)) == 1
        assert Encode.encode(records) == {:ok, with_crc(body)}
      end
    end
  end

  describe "fields with fewer bytes than one element of their base type" do
    # record (20) definition with heart_rate (3, uint8) and the field under test, then one data message.
    # Field 7 is power (uint16), field 69 left_power_phase (a uint8 array).
    for {label, field_def, bytes} <- [
          {"a size-0 uint16 field", <<7, 0, 0x84>>, <<>>},
          {"a size-0 array field", <<69, 0, 2>>, <<>>}
        ] do
      test "#{label} decodes as invalid and keeps its empty bytes" do
        body = <<0x40, 0, 0, 20::little-16, 2, 3, 1, 2>> <> unquote(field_def) <> <<0x00, 60>> <> unquote(bytes)

        assert {:ok, records} = Decode.decode(with_crc(body))
        assert [%{fields: [heart_rate, empty]}] = data(records)

        assert heart_rate.raw_value == 60
        assert {empty.raw_value, empty.bytes} == {nil, <<>>}
        assert empty.value == nil
        assert Encode.encode(records) == {:ok, with_crc(body)}
      end
    end

    @uint16_ids @developer_data_id <> <<0x01, 0>> <> @field_description <> <<0x02, 0, 1, 0x84>>

    test "a size-0 developer field declared uint16 decodes as invalid and keeps its empty bytes" do
      body = @uint16_ids <> <<0x60, 0, 0, 20::little-16, 1, 3, 1, 2, 1, 1, 0, 0>> <> <<0x00, 60>>

      assert {:ok, records} = Decode.decode(with_crc(body))
      assert [%{fields: [_, empty]}] = Enum.filter(data(records), &(&1.local_mesg_num == 0))

      assert {empty.raw_value, empty.bytes} == {nil, <<>>}
      assert empty.value == nil
      assert Encode.encode(records) == {:ok, with_crc(body)}
    end

    for {size, bytes, raw_value} <- [{1, <<7>>, 7}, {3, <<1, 2, 3>>, [1, 2, 3]}] do
      test "a developer field declared uint16 with size #{size} decodes as bytes" do
        body =
          @uint16_ids <>
            <<0x60, 0, 0, 20::little-16, 1, 3, 1, 2, 1, 1, unquote(size), 0>> <> <<0x00, 60>> <> unquote(bytes)

        assert {:ok, records} = Decode.decode(with_crc(body))
        assert [%{fields: [_, misaligned]}] = Enum.filter(data(records), &(&1.local_mesg_num == 0))

        assert misaligned.field_def.base_type.name == :byte
        assert {misaligned.raw_value, misaligned.bytes} == {unquote(raw_value), unquote(bytes)}
        assert Encode.encode(records) == {:ok, with_crc(body)}
      end
    end
  end

  defp framed(body), do: <<12, 16, 0::16, byte_size(body)::little-32, ".FIT">> <> body

  defp with_crc(body) do
    input = framed(body)
    input <> <<ExtFit.CRC.crc(input)::little-16>>
  end

  defp data(records), do: Enum.filter(records, &match?(%ExtFit.Record.FitData{}, &1))

  defp assert_contract(input, records, rest) do
    encoded = Encode.encode!(records) <> rest

    case ByteDiff.first_difference(input, encoded, records) do
      nil -> :ok
      difference -> flunk("encode!(records) <> rest differs from the input\n" <> difference)
    end
  end
end
