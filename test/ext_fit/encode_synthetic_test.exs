defmodule ExtFit.EncodeSyntheticTest do
  use ExUnit.Case, async: true

  # Hand-built files for what no fixture contains. Each one is encoded, decoded and encoded again:
  # the second encoding must write the bytes of the first.

  import Bitwise

  alias ExtFit.Decode
  alias ExtFit.Encode
  alias ExtFit.Record.FitCrc
  alias ExtFit.Record.FitData
  alias ExtFit.Record.FitDefinition
  alias ExtFit.Types
  alias ExtFit.Types.FieldData
  alias ExtFit.Types.FieldDefinition

  # The file_id messages of a decoded fixture give the header and the profile fields.
  setup_all do
    %{records: [header, definition | _]} = ExtFit.Fixtures.decoded!("WeightScaleSingleUser.fit")

    %{header: header, base: definition}
  end

  describe "64-bit fields" do
    # The profile's invalid value of uint64 is 0 and the decoder reads it as such, so the uint64
    # values are not zero and there is no invalid uint64 here.
    for endian <- [:little, :big] do
      test "float64, sint64, uint64z and uint64 in #{endian} endian", %{header: header, base: base} do
        definition =
          definition(base, 0, unquote(endian), [{3, :float64, 8}, {5, :sint64, 8}, {0, :uint64z, 8}, {1, :uint64, 8}])

        rows = [
          [-3.25, -0x8000000000000000, 0xFFFFFFFFFFFFFFFF, 0xFFFFFFFFFFFFFFFF],
          [1.0e300, 0x7FFFFFFFFFFFFFFE, 1, 1],
          [nil, nil, nil, 0x8000000000000000]
        ]

        {_encoded, decoded} = roundtrip([header, definition | Enum.map(rows, &data(definition, &1))])

        assert raw_values(decoded) == rows
      end
    end
  end

  describe "sint8 fields" do
    # The profile's invalid value of sint8 is 0x7F, so 127 reads as nil. Each endian has its own signed clause in
    # `Decode.read_single_value/5`, so both run.
    for endian <- [:little, :big] do
      test "decode as signed integers, alone and in an array, in #{endian} endian", %{header: header, base: base} do
        definition = definition(base, 0, unquote(endian), [{3, :sint8, 1}, {5, :sint8, 3}])

        rows = [
          [-5, [-128, 126, nil]],
          [nil, [-1, nil, nil]],
          [-128, [0, 1, -2]],
          [126, nil]
        ]

        {encoded, decoded} = roundtrip([header, definition | Enum.map(rows, &data(definition, &1))])

        assert raw_values(decoded) == rows

        assert [%FitData{fields: [%FieldData{bytes: <<0xFB>>}, %FieldData{bytes: <<0x80, 0x7E, 0x7F>>}]} | _] =
                 data_records(decoded)

        assert :binary.part(encoded, byte_size(encoded) - 6, 4) == <<0x7E, 0x7F, 0x7F, 0x7F>>
      end
    end
  end

  describe "strings" do
    test "a string that fills its field has no NUL", %{header: header, base: base} do
      definition = definition(base, 0, :little, [{8, :string, 4}])

      {encoded, decoded} = roundtrip([header, definition, data(definition, ["abcd"])])

      assert raw_values(decoded) == [["abcd"]]
      assert [%FitData{fields: [%FieldData{bytes: "abcd"}]}] = data_records(decoded)
      assert :binary.part(encoded, byte_size(encoded) - 6, 4) == "abcd"
    end

    # The decoder reads a string up to its first NUL, as FitCSVTool does, so "cd" is only in the bytes.
    test "a list of strings is NUL-separated in a size-8 field, the decoder reads the first", %{
      header: header,
      base: base
    } do
      definition = definition(base, 0, :little, [{8, :string, 8}])

      {encoded, decoded} = roundtrip([header, definition, data(definition, [["ab", "cd"]])])

      assert raw_values(decoded) == [["ab"]]
      assert [%FitData{fields: [%FieldData{bytes: <<"ab", 0, "cd", 0, 0, 0>>}]}] = data_records(decoded)
      assert :binary.part(encoded, byte_size(encoded) - 10, 8) == <<"ab", 0, "cd", 0, 0, 0>>
    end
  end

  describe "compressed timestamp headers" do
    test "write local message numbers 0 to 3 and the time offset in the record header", %{header: header, base: base} do
      definitions =
        for {local, type, size} <- [{0, :uint8, 1}, {1, :uint16, 2}, {2, :uint32, 4}, {3, :uint64, 8}],
            do: definition(base, local, :big, [{3, type, size}])

      # Time offsets at both ends of 0..31, locals not in the order of their definitions.
      rows = [{3, 31, 0x0102030405060708}, {0, 0, 7}, {2, 17, 0xFFFFFFFE}, {1, 5, 0x0102}]

      datas =
        for {local, time_offset, value} <- rows,
            do: data(Enum.at(definitions, local), [value], time_offset: time_offset)

      {encoded, decoded} = roundtrip([header | definitions] ++ datas)

      assert raw_values(decoded) == for({_local, _offset, value} <- rows, do: [value])

      decoded_rows =
        for %FitData{local_mesg_num: local, time_offset: time_offset, __chunk__: %{offset: offset}} <-
              data_records(decoded) do
          {local, time_offset, :binary.at(encoded, offset)}
        end

      header_bytes =
        for {local, time_offset, _value} <- rows, do: {local, time_offset, 0x80 ||| local <<< 5 ||| time_offset}

      assert decoded_rows == header_bytes
    end
  end

  describe "file CRC" do
    # `@crc_zero_value` is the one uint16 for which the CRC of this file is 0, found by trying them all.
    @crc_zero_value 0x90FD

    test "a computed CRC of 0 is written and read back as no CRC", %{header: header, base: base} do
      definition = definition(base, 0, :little, [{3, :uint16, 2}])
      {encoded, decoded} = roundtrip([header, definition, data(definition, [@crc_zero_value])])

      assert :binary.part(encoded, byte_size(encoded) - 2, 2) == <<0, 0>>
      assert ExtFit.CRC.crc(binary_part(encoded, 0, byte_size(encoded) - 2)) == 0
      assert %FitCrc{crc: nil, matched: true} = List.last(decoded)
    end
  end

  # A definition of the fields `{num, base type name, size}` taken from the profile message of `base`.
  defp definition(%FitDefinition{} = base, local, endian, fields) do
    field_defs =
      for {num, type, size} <- fields do
        base_type = Types.base_type_by_name(type)
        {_name, field} = Enum.find(base.mesg_type.fields, &(elem(&1, 1).num == num))

        %FieldDefinition{field: field, num: num, size: size, base_type: base_type, base_type_byte: base_type.id}
      end

    %{base | local_mesg_num: local, endian: endian, field_defs: field_defs, __chunk__: nil}
  end

  defp data(%FitDefinition{} = definition, values, opts \\ []) do
    fields =
      Enum.zip_with(definition.field_defs, values, fn field_def, value ->
        %FieldData{field_def: field_def, field: field_def.field, raw_value: value}
      end)

    struct!(FitData, [local_mesg_num: definition.local_mesg_num, def_mesg: definition, fields: fields] ++ opts)
  end

  # Closes the file with a CRC, encodes with recomputed checksums, decodes the output and encodes the
  # decoded records.
  defp roundtrip(records) do
    assert {:ok, encoded} = Encode.encode(records ++ [%FitCrc{crc: 0}], checksums: :recompute)
    assert {:ok, decoded} = Decode.decode(encoded)
    assert Encode.encode(decoded) == {:ok, encoded}

    {encoded, decoded}
  end

  defp data_records(records), do: Enum.filter(records, &match?(%FitData{}, &1))

  # The raw values of the fields the definitions describe, one list per data message.
  defp raw_values(records) do
    for %FitData{fields: fields} <- records do
      for %FieldData{field_def: %FieldDefinition{}, raw_value: raw_value} <- fields, do: raw_value
    end
  end
end
