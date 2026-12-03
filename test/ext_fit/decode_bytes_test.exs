defmodule ExtFit.DecodeBytesTest do
  use ExUnit.Case, async: true

  import Bitwise
  import ExUnit.CaptureLog

  alias ExtFit.Decode
  alias ExtFit.Record.FitCrc
  alias ExtFit.Record.FitData
  alias ExtFit.Record.FitDefinition
  alias ExtFit.Record.FitHeader
  alias ExtFit.Types.DevFieldDefinition
  alias ExtFit.Types.Field
  alias ExtFit.Types.FieldData
  alias ExtFit.Types.FieldDefinition

  @files ExtFit.Fixtures.dir()
  @misaligned "coros-pace-2-cycling-misaligned-fields.fit"

  setup_all do
    %{decoded: ExtFit.Fixtures.decoded()}
  end

  describe "bytes" do
    test "header byte and field bytes rebuild every record exactly", %{decoded: decoded} do
      for %{name: name, input: input, records: records} <- decoded,
          %FitData{} = data <- records do
        original = binary_part(input, data.__chunk__.offset, data.__chunk__.size)
        payload = data |> definition_backed() |> Enum.map_join(& &1.bytes)

        assert header_byte(data) <> payload == original,
               "#{name}: record #{data.__chunk__.index} does not rebuild"
      end
    end

    test "compressed headers keep the time offset of their timestamp field", %{decoded: decoded} do
      compressed =
        for %{records: records} <- decoded,
            %FitData{time_offset: time_offset} = data when time_offset != nil <- records,
            do: data

      assert compressed != []

      for %FitData{fields: [timestamp | _]} = data <- compressed do
        assert %FieldData{field_def: nil, bytes: nil} = timestamp
        assert data.time_offset == timestamp.raw_value
        assert data.reserved_bits == 0
      end
    end

    test "component fields have no bytes", %{decoded: decoded} do
      components =
        for %{records: records} <- decoded,
            %FitData{fields: fields} <- records,
            %FieldData{parent_field: %ExtFit.Types.ComponentField{}} = fd <- fields,
            do: fd

      assert components != []
      assert Enum.all?(components, &(&1.bytes == nil))
    end

    test "every definition-backed field has bytes of its definition size", %{decoded: decoded} do
      fields = for %{records: records} <- decoded, %FitData{} = data <- records, fd <- definition_backed(data), do: fd

      assert fields != []
      assert Enum.all?(fields, &(byte_size(&1.bytes) == &1.field_def.size))
    end

    test "inspect hides the kept bytes and header bits", %{decoded: decoded} do
      %{records: [header | records]} = Enum.find(decoded, &(&1.name == "Activity.fit"))
      data = Enum.find(records, &match?(%FitData{}, &1))
      definition = Enum.find(records, &match?(%FitDefinition{}, &1))
      field_data = data |> definition_backed() |> hd()

      for {struct, keys} <- [
            {header, ~w(extra)},
            {data, ~w(reserved_bits)},
            {definition, ~w(reserved_bits)},
            {field_data, ~w(bytes)},
            {field_data.field_def, ~w(base_type_byte)}
          ],
          key <- keys do
        refute inspect(struct) =~ "#{key}:"
      end
    end
  end

  describe "read_field_raw_value/3" do
    test "returns the raw value of every definition-backed field", %{decoded: decoded} do
      fields =
        for %{records: records} <- decoded,
            %FitData{def_mesg: %{endian: endian}} = data <- records,
            fd <- definition_backed(data),
            do: {endian, fd}

      assert Enum.any?(fields, fn {_endian, fd} -> fd.field_def.field == nil end)
      assert Enum.any?(fields, fn {_endian, fd} -> fd.field_def.field != nil and fd.raw_value == nil end)
      assert Enum.any?(fields, fn {_endian, fd} -> is_list(fd.raw_value) end)
      assert Enum.any?(fields, fn {_endian, fd} -> is_binary(fd.raw_value) end)

      for {endian, fd} <- fields do
        assert Decode.read_field_raw_value(fd.bytes, endian, fd.field_def) == fd.raw_value
      end
    end
  end

  describe "read_field_raw_value/3 on bytes that aren't a value" do
    defp typed_field_def(type, size) do
      %FieldDefinition{
        num: 1,
        size: size,
        base_type: ExtFit.Types.base_type_by_name(type),
        field: %Field{name: "field", num: 1}
      }
    end

    test "NaN and infinity float bit patterns are nil, alone and in an array" do
      patterns = %{
        float32: {4, [0x7FC00000, 0x7F800000, 0xFF800000]},
        float64: {8, [0x7FF8000000000000, 0x7FF0000000000000, 0xFFF0000000000000]}
      }

      for {type, {size, bit_patterns}} <- patterns, endian <- [:little, :big], pattern <- bit_patterns do
        bin = if endian == :big, do: <<pattern::size(size * 8)-big>>, else: <<pattern::size(size * 8)-little>>

        assert Decode.read_field_raw_value(bin, endian, typed_field_def(type, size)) == nil, "#{type} #{endian}"

        assert Decode.read_field_raw_value(bin <> bin, endian, typed_field_def(type, size * 2)) == nil,
               "#{type} #{endian} array"
      end
    end

    test "a finite float keeps its value next to a NaN in an array" do
      field_def = typed_field_def(:float32, 8)

      assert Decode.read_field_raw_value(<<1.5::float-32-big, 0x7FC00000::32>>, :big, field_def) == [1.5, nil]
    end

    test "a signed or float value whose bytes don't fill its base type is nil" do
      for endian <- [:little, :big] do
        assert Decode.read_field_raw_value(<<1, 2, 3>>, endian, typed_field_def(:sint16, 3)) == nil
        assert Decode.read_field_raw_value(<<1, 2, 3, 4, 5>>, endian, typed_field_def(:sint32, 5)) == nil
        assert Decode.read_field_raw_value(<<1, 2, 3, 4, 5>>, endian, typed_field_def(:float32, 5)) == nil
      end
    end
  end

  describe "sint8 bytes" do
    test "read as signed integers, alone and in an array, the invalid sentinel as nil" do
      for endian <- [:little, :big] do
        assert Decode.read_field_raw_value(<<0xFB>>, endian, typed_field_def(:sint8, 1)) == -5
        assert Decode.read_field_raw_value(<<0x80>>, endian, typed_field_def(:sint8, 1)) == -128
        assert Decode.read_field_raw_value(<<0x7E>>, endian, typed_field_def(:sint8, 1)) == 126
        assert Decode.read_field_raw_value(<<0x7F>>, endian, typed_field_def(:sint8, 1)) == nil

        assert Decode.read_field_raw_value(<<0x80, 0x7E, 0x7F, 0xFF>>, endian, typed_field_def(:sint8, 4)) ==
                 [-128, 126, nil, -1]
      end
    end
  end

  describe "sint8 developer field" do
    test "decodes as a signed integer" do
      %{input: input, records: records} = decode_fixture("DeveloperData.fit")

      %FitData{__chunk__: %{index: index, offset: offset, size: size}} =
        Enum.find(records, &dev_field(&1, "doughnuts_earned"))

      # The developer fields follow the others, doughnuts_earned is the last byte of its record.
      last = offset + size - 1
      <<head::binary-size(^last), 1, tail::binary>> = input

      assert {:ok, changed_records} = Decode.decode(head <> <<0xFB>> <> tail, verify_crc: false)

      assert %FieldData{raw_value: -5, bytes: <<0xFB>>} =
               changed_records |> Enum.at(index) |> dev_field("doughnuts_earned")
    end
  end

  describe "base_type_byte" do
    test "is the id of the base type", %{decoded: decoded} do
      field_defs =
        for %{name: name, records: records} <- decoded,
            name != @misaligned,
            %FitDefinition{} = definition <- records,
            fd <- definition.field_defs,
            do: fd

      assert field_defs != []

      for %FieldDefinition{base_type: base_type, base_type_byte: byte} <- field_defs do
        assert byte == base_type.id
      end
    end

    test "keeps the original type of a misaligned field", %{decoded: decoded} do
      %{records: records} = Enum.find(decoded, &(&1.name == @misaligned))

      field_defs = for %FitDefinition{field_defs: field_defs} <- records, fd <- field_defs, do: fd
      misaligned = Enum.filter(field_defs, &(&1.base_type_byte != &1.base_type.id))

      assert length(misaligned) == 5

      for %FieldDefinition{base_type: base_type, base_type_byte: byte, size: size} <- misaligned do
        assert base_type.name == :byte
        assert rem(size, byte |> band(0x1F) |> ExtFit.Types.base_type_by_num() |> Map.fetch!(:size)) != 0
      end
    end
  end

  describe "header" do
    test "keeps the bytes past 14 as extra" do
      %{input: input, records: [original_header | original_rest]} = decode_fixture("2013-02-06-12-11-14.fit")

      <<14, first_part::binary-size(11), header_crc::binary-size(2), body::binary>> = input
      extra = <<0xAB, 0xCD>>
      changed = <<16>> <> first_part <> header_crc <> extra <> body

      log = capture_log(fn -> send(self(), {:decoded, Decode.decode(changed, verify_crc: false)}) end)
      assert_received {:decoded, {:ok, [%FitHeader{} = header | rest]}}

      assert log =~ "Header is not valid size"
      assert header.extra == extra
      assert header.header_size == 16
      assert header.crc == nil
      assert original_header.crc == nil
      assert original_header.extra == <<>>
      assert without_chunks(rest) == without_chunks(original_rest)
    end

    test "keeps the bytes past 14 as extra next to a stored header CRC" do
      %{input: input, records: [original_header | original_rest]} = decode_fixture("avg-speed.fit")

      <<14, first_part::binary-size(11), header_crc::binary-size(2), body::binary>> = input
      <<stored::16-little>> = header_crc
      extra = <<0xAB, 0xCD>>
      changed = <<16>> <> first_part <> header_crc <> extra <> body

      log = capture_log(fn -> send(self(), {:decoded, Decode.decode(changed, verify_crc: false)}) end)
      assert_received {:decoded, {:ok, [%FitHeader{} = header | rest]}}

      assert log =~ "Header is not valid size"
      assert header.extra == extra
      assert header.header_size == 16
      assert %FitCrc{crc: ^stored, matched: nil} = header.crc
      assert stored != 0
      assert original_header.extra == <<>>
      assert without_chunks(rest) == without_chunks(original_rest)
    end

    test "keeps a type frame that is not ASCII as the raw bytes" do
      %{input: input} = decode_fixture("Activity.fit")

      <<head::binary-size(8), ".FIT", body::binary>> = input
      changed = head <> <<".FI", 0xFF>> <> body

      assert {:ok, [%FitHeader{type_frame: type_frame} | _]} = Decode.decode(changed, verify_crc: false)
      assert type_frame == <<".FI", 0xFF>>
    end
  end

  describe "reserved bit 4" do
    test "of a data header decodes the record as usual and is kept" do
      assert_reserved_bit_kept(FitData)
    end

    test "of a definition header decodes the record as usual and is kept" do
      assert_reserved_bit_kept(FitDefinition)
    end
  end

  defp assert_reserved_bit_kept(module) do
    %{input: input, records: records} = decode_fixture("Activity.fit")

    target = Enum.find(records, &(is_struct(&1, module) and &1.time_offset == nil))
    %{offset: offset} = target.__chunk__

    <<head::binary-size(^offset), byte, tail::binary>> = input
    changed = head <> <<byte ||| 0x10>> <> tail

    assert {:ok, changed_records} = Decode.decode(changed, verify_crc: false)
    assert length(changed_records) == length(records)

    changed_target = Enum.at(changed_records, target.__chunk__.index)
    assert changed_target.reserved_bits == 0x10
    assert target.reserved_bits == 0

    assert Enum.count(changed_records, &(Map.get(&1, :reserved_bits) == 0x10)) == 1
    assert without_reserved_bits(changed_records) == without_reserved_bits(records)
  end

  defp decode_fixture(name) do
    input = File.read!(Path.join(@files, name))
    {:ok, records} = Decode.decode(input, verify_crc: false)
    %{input: input, records: records}
  end

  defp definition_backed(%FitData{fields: fields}) do
    Enum.filter(fields, &match?(%{field_def: %type{}} when type in [FieldDefinition, DevFieldDefinition], &1))
  end

  defp dev_field(%FitData{fields: fields}, name) do
    Enum.find(fields, &match?(%FieldData{field_def: %DevFieldDefinition{field: %{name: ^name}}}, &1))
  end

  defp dev_field(_record, _name), do: nil

  defp header_byte(%FitData{time_offset: nil} = data) do
    dev = if data.is_developer_data, do: 0x20, else: 0
    <<dev ||| data.reserved_bits ||| data.local_mesg_num>>
  end

  defp header_byte(%FitData{time_offset: time_offset, local_mesg_num: local_mesg_num}) do
    <<1::1, local_mesg_num::2, time_offset::5>>
  end

  defp without_chunks(records), do: Enum.map(records, &without_chunk/1)

  # Later FitData embed the definition, so the bit shows up there too.
  defp without_reserved_bits(records) do
    records |> without_chunks() |> Enum.map(&reset_reserved_bits/1)
  end

  defp reset_reserved_bits(%FitData{def_mesg: def_mesg} = data),
    do: %{data | reserved_bits: 0, def_mesg: reset_reserved_bits(def_mesg)}

  defp reset_reserved_bits(%FitDefinition{} = definition), do: %{definition | reserved_bits: 0}
  defp reset_reserved_bits(record), do: record

  defp without_chunk(%FitData{def_mesg: def_mesg} = data),
    do: %{data | __chunk__: nil, def_mesg: without_chunk(def_mesg)}

  defp without_chunk(record), do: %{record | __chunk__: nil}
end
