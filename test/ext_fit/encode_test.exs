defmodule ExtFit.EncodeTest do
  use ExUnit.Case, async: true

  alias ExtFit.ByteDiff
  alias ExtFit.Encode
  alias ExtFit.Record.FitCrc
  alias ExtFit.Record.FitData
  alias ExtFit.Record.FitDefinition
  alias ExtFit.Record.FitHeader
  alias ExtFit.Types.DevFieldDefinition
  alias ExtFit.Types.FieldDefinition

  doctest Encode

  setup_all do
    %{activity: ExtFit.Fixtures.decoded!("Activity.fit")}
  end

  setup %{activity: %{records: records}}, do: %{records: records}

  describe "roundtrip" do
    test "encode! returns the binary", %{activity: %{input: input, records: records}} do
      assert Encode.encode!(records) == input
    end

    # The file CRC 0 decodes to `crc: nil`.
    test "a stored file CRC of zero" do
      %{input: input} = ExtFit.Fixtures.decoded!("WeightScaleSingleUser.fit")
      zero_crc = binary_part(input, 0, byte_size(input) - 2) <> <<0, 0>>

      assert {:ok, records} = ExtFit.Decode.decode(zero_crc)
      assert Encode.encode(records) == {:ok, zero_crc}
    end
  end

  describe "checksums: :recompute" do
    # A recomputed CRC can share a byte with the stored one, so the differing offsets are some of
    # the mismatched CRC offsets, and there is a difference when a CRC mismatched.
    test "writes the stored bytes for sub-files whose CRCs matched and only the CRC bytes of the others" do
      failures =
        for %{name: name, input: input, records: records} <- ExtFit.Fixtures.decoded(),
            {:ok, output} = Encode.encode(records, checksums: :recompute),
            expected = mismatched_crc_offsets(records),
            differing = differing_offsets(input, output),
            byte_size(output) != byte_size(input) or differing -- expected != [] or
              (expected != [] and differing == []),
            do: "#{name}: #{ByteDiff.first_difference(input, output, records)}"

      assert failures == []
    end

    test "the rewritten CRC bytes are the CRC of the sub-file's preceding bytes" do
      mismatched =
        for name <- ["invalid/activity-activity-filecrc.fit", "invalid/activity-filecrc.fit"],
            %{records: records} <- [ExtFit.Fixtures.decoded!(name)],
            %FitCrc{matched: false} = crc <- records,
            do: {records, crc}

      assert length(mismatched) == 2

      for {records, %FitCrc{__chunk__: %{offset: offset}} = crc} <- mismatched do
        {:ok, output} = Encode.encode(records, checksums: :recompute)

        %FitHeader{__chunk__: %{offset: start}} =
          records |> Enum.take_while(&(&1 != crc)) |> Enum.filter(&match?(%FitHeader{}, &1)) |> List.last()

        assert binary_part(output, offset, 2) ==
                 <<ExtFit.CRC.crc(binary_part(output, start, offset - start))::little-16>>
      end
    end

    test "derives body_size and the file CRC from the encoded bytes", %{activity: %{records: records, input: input}} do
      [header | rest] = records
      reset = [%{header | body_size: 0} | Enum.drop(rest, -1)] ++ [%FitCrc{crc: 0}]

      assert Encode.encode(reset) != {:ok, input}
      assert Encode.encode(reset, checksums: :recompute) == {:ok, input}
    end

    test "a sub-file without a FitCrc gets no CRC, also when the next header closes it", %{
      activity: %{records: records, input: input}
    } do
      without_crc = binary_part(input, 0, byte_size(input) - 2)
      open = Enum.drop(records, -1)

      assert Encode.encode(open, checksums: :recompute) == {:ok, without_crc}
      assert Encode.encode(open ++ records, checksums: :recompute) == {:ok, without_crc <> input}
    end

    test "restores the header CRC of a 14-byte header, a zero or missing one stays 0" do
      %{records: [header | rest] = records, input: input} = ExtFit.Fixtures.decoded!("DeveloperData.fit")

      assert %FitHeader{header_size: 14, crc: %FitCrc{matched: true}} = header

      changed = [%{header | crc: %FitCrc{crc: header.crc.crc + 1}} | rest]

      assert Encode.encode(changed) != {:ok, input}
      assert Encode.encode(changed, checksums: :recompute) == {:ok, input}

      for crc <- [nil, %FitCrc{crc: nil}, %FitCrc{crc: 0}] do
        assert {:ok, output} = Encode.encode([%{header | crc: crc} | rest], checksums: :recompute)
        assert binary_part(output, 12, 2) == <<0, 0>>
      end

      assert {:ok, ^input} = Encode.encode(records, checksums: :recompute)
    end

    test "checks the recomputed values like the stored ones", %{activity: %{records: [header | _]}} do
      with_crc = %{header | crc: %FitCrc{crc: 5}, header_size: 12}

      assert Encode.encode([with_crc], checksums: :recompute) == {:error, {:out_of_range, 0, :header_size, 12}}

      assert {:ok, _binary} = Encode.encode([%{header | body_size: 0x100000000}], checksums: :recompute)
    end
  end

  describe "options" do
    test "an unknown key raises", %{records: records} do
      assert_raise ArgumentError, ~r/checksum/, fn -> Encode.encode(records, checksum: :recompute) end
    end

    test "an unknown checksums value raises", %{records: records} do
      assert_raise ArgumentError, ~r/:recopmute/, fn -> Encode.encode(records, checksums: :recopmute) end
      assert_raise ArgumentError, ~r/:recopmute/, fn -> Encode.encode!(records, checksums: :recopmute) end
    end

    test ":preserve is the default", %{records: records} do
      assert Encode.encode(records, checksums: :preserve) == Encode.encode(records)
    end

    test "an unknown field_bytes value raises", %{records: records} do
      assert_raise ArgumentError, ~r/expected :field_bytes to be :prefer or :ignore, got: :strict/, fn ->
        Encode.encode(records, field_bytes: :strict)
      end

      assert_raise ArgumentError, ~r/expected :field_bytes to be :prefer or :ignore, got: nil/, fn ->
        Encode.encode!(records, field_bytes: nil)
      end
    end

    test "field_bytes: :prefer is the default", %{records: records} do
      assert Encode.encode(records, field_bytes: :prefer) == Encode.encode(records)
    end
  end

  describe "typed values" do
    test "a field without kept bytes is encoded from its raw value", %{activity: %{input: input}, records: records} do
      {_index, _fd, changed} = change_field(records, &%{&1 | bytes: nil})

      assert Encode.encode(changed) == {:ok, input}
    end

    test "a field without kept bytes and an edited raw value decodes back to it", %{records: records} do
      {index, fd, changed} = change_field(records, &%{&1 | bytes: nil, raw_value: new_value(&1.raw_value)})

      assert {:ok, encoded} = Encode.encode(changed, checksums: :recompute)
      assert {:ok, decoded} = ExtFit.Decode.decode(encoded)
      assert field_at(decoded, index, fd) == new_value(fd.raw_value)
    end

    test "field_bytes: :ignore encodes every field from its raw value", %{activity: %{input: input}, records: records} do
      assert Encode.encode(records, field_bytes: :ignore) == {:ok, input}
    end

    test "field_bytes: :ignore skips the stale check and the kept bytes", %{records: records} do
      {index, fd, changed} = change_field(records, &%{&1 | raw_value: new_value(&1.raw_value), bytes: <<>>})

      assert {:error, {:field_size_mismatch, ^index, _num, _size, 0}} = Encode.encode(changed)
      assert {:ok, encoded} = Encode.encode(changed, field_bytes: :ignore, checksums: :recompute)
      assert {:ok, decoded} = ExtFit.Decode.decode(encoded)
      assert field_at(decoded, index, fd) == new_value(fd.raw_value)
    end

    test "field_bytes: :ignore writes edited raw values the kept bytes would reject", %{records: records} do
      {index, fd, changed} = change_field(records, &%{&1 | raw_value: new_value(&1.raw_value)})

      assert {:error, {:stale_field_bytes, ^index, _num}} = Encode.encode(changed)
      assert {:ok, encoded} = Encode.encode(changed, field_bytes: :ignore, checksums: :recompute)
      assert {:ok, decoded} = ExtFit.Decode.decode(encoded)
      assert field_at(decoded, index, fd) == new_value(fd.raw_value)
    end
  end

  describe "errors" do
    test "encode! raises ArgumentError with the inspected reason", %{records: records} do
      assert_raise ArgumentError, ~r/\{:record_outside_file, 0\}/, fn -> Encode.encode!(tl(records)) end
    end

    test "a record before any header", %{records: records} do
      assert Encode.encode(tl(records)) == {:error, {:record_outside_file, 0}}
    end

    test "a record after the CRC closed the file", %{records: records} do
      data = Enum.find(records, &match?(%FitData{}, &1))

      assert Encode.encode(records ++ [data]) == {:error, {:record_outside_file, length(records)}}
    end

    test "a bad header is reported before the errors of the records after it", %{records: records} do
      {_index, _fd, [header | rest]} = change_field(records, &%{&1 | raw_value: &1.raw_value + 1})

      assert {:error, {:stale_field_bytes, _index, _field_num}} = Encode.encode([header | rest])
      assert Encode.encode([%{header | proto_ver: -1} | rest]) == {:error, {:out_of_range, 0, :proto_ver, -1}}
    end

    test "kept bytes that no longer match the raw value", %{records: records} do
      {index, fd, changed} = change_field(records, &%{&1 | raw_value: &1.raw_value + 1})

      assert Encode.encode(changed) == {:error, {:stale_field_bytes, index, fd.field_def.num}}
    end

    test "a field without kept bytes whose raw value cannot be encoded", %{records: records} do
      {index, fd, changed} = change_field(records, &%{&1 | bytes: nil, raw_value: 1_000_000_000_000_000_000_000})
      num = fd.field_def.num

      assert Encode.encode(changed) == {:error, {:invalid_field_value, index, num, :out_of_range}}

      {index, fd, changed} = change_field(records, &%{&1 | bytes: nil, raw_value: "text"})
      assert Encode.encode(changed) == {:error, {:invalid_field_value, index, fd.field_def.num, :wrong_type}}
    end

    test "a raw value that cannot be encoded under field_bytes: :ignore", %{records: records} do
      {index, fd, changed} = change_field(records, &%{&1 | raw_value: -1_000_000_000_000_000_000_000})

      assert Encode.encode(changed, field_bytes: :ignore) ==
               {:error, {:invalid_field_value, index, fd.field_def.num, :out_of_range}}
    end

    test "kept bytes of another size than the definition, checked before staleness", %{records: records} do
      {index, fd, changed} = change_field(records, &%{&1 | bytes: binary_part(&1.bytes, 0, &1.field_def.size - 1)})
      size = fd.field_def.size

      assert Encode.encode(changed) == {:error, {:field_size_mismatch, index, fd.field_def.num, size, size - 1}}
    end

    test "a data message whose definition is not the active one", %{records: records} do
      index = Enum.find_index(records, &match?(%FitData{}, &1))
      %FitData{def_mesg: def_mesg, local_mesg_num: local} = data = Enum.at(records, index)
      other = %{data | def_mesg: %{def_mesg | global_mesg_num: def_mesg.global_mesg_num + 1}}

      assert Encode.encode(List.replace_at(records, index, other)) == {:error, {:definition_mismatch, index, local}}
    end

    test "a data message before any definition of its local message number", %{records: records} do
      [header | _] = records
      data = Enum.find(records, &match?(%FitData{}, &1))

      assert Encode.encode([header, data]) == {:error, {:definition_mismatch, 1, data.local_mesg_num}}
    end

    test "a data message missing a definition-backed field", %{records: records} do
      index = Enum.find_index(records, &match?(%FitData{time_offset: nil}, &1))
      %FitData{fields: [_dropped | rest], def_mesg: def_mesg} = data = Enum.at(records, index)
      expected = length(def_mesg.field_defs ++ def_mesg.dev_field_defs)

      assert Encode.encode(List.replace_at(records, index, %{data | fields: rest})) ==
               {:error, {:field_count_mismatch, index, expected, expected - 1}}
    end

    test "a local message number the record header cannot hold", %{records: records} do
      index = Enum.find_index(records, &match?(%FitData{time_offset: nil}, &1))
      data = Enum.at(records, index)

      for changed <- [%{data | time_offset: 3, local_mesg_num: 4}, %{data | local_mesg_num: 16}] do
        assert Encode.encode(List.replace_at(records, index, changed)) ==
                 {:error, {:invalid_local_mesg_num, index, changed.local_mesg_num}}
      end

      definition_index = Enum.find_index(records, &match?(%FitDefinition{}, &1))
      definition = Enum.at(records, definition_index)

      assert Encode.encode(List.replace_at(records, definition_index, %{definition | local_mesg_num: 16})) ==
               {:error, {:invalid_local_mesg_num, definition_index, 16}}
    end

    test "values the bytes of the file cannot hold", %{records: records} do
      header_index = Enum.find_index(records, &match?(%FitHeader{}, &1))
      crc_index = Enum.find_index(records, &match?(%FitCrc{}, &1))
      definition_index = Enum.find_index(records, &match?(%FitDefinition{}, &1))
      data_index = Enum.find_index(records, &match?(%FitData{time_offset: nil}, &1))

      cases = [
        {header_index, :header_size, 256, &%{&1 | header_size: 256}},
        {header_index, :proto_ver, -1, &%{&1 | proto_ver: -1}},
        {header_index, :profile_ver, 0x10000, &%{&1 | profile_ver: 0x10000}},
        {header_index, :profile_ver, -1, &%{&1 | profile_ver: -1}},
        {header_index, :body_size, 0x100000000, &%{&1 | body_size: 0x100000000}},
        {header_index, :body_size, -1, &%{&1 | body_size: -1}},
        {header_index, :crc, 0x10000, &%{&1 | header_size: 14, crc: %FitCrc{crc: 0x10000}}},
        {crc_index, :crc, 0x10000, &%{&1 | crc: 0x10000}},
        {definition_index, :reserved_bits, 0x20, &%{&1 | reserved_bits: 0x20}},
        {definition_index, :global_mesg_num, 0x10000, &%{&1 | global_mesg_num: 0x10000}},
        {definition_index, :field_num, 256, &update_field_def(&1, :num, 256)},
        {definition_index, :field_size, 256, &update_field_def(&1, :size, 256)},
        {definition_index, :base_type_byte, 256, &update_field_def(&1, :base_type_byte, 256)},
        {data_index, :reserved_bits, 0x20, &%{&1 | reserved_bits: 0x20}},
        {data_index, :time_offset, 32, &%{&1 | time_offset: 32, local_mesg_num: 0}}
      ]

      for {index, key, value, change} <- cases do
        changed = List.update_at(records, index, change)

        assert Encode.encode(changed) == {:error, {:out_of_range, index, key, value}}, "#{key}: #{value}"
      end
    end

    test "developer field definitions out of range" do
      %{records: records} = ExtFit.Fixtures.decoded!("DeveloperData.fit")

      index =
        Enum.find_index(records, &match?(%FitDefinition{dev_field_defs: [%DevFieldDefinition{} | _]}, &1))

      for {key, field} <- [dev_field_num: :num, dev_field_size: :size, dev_data_index: :dev_data_index] do
        changed =
          List.update_at(records, index, fn %FitDefinition{dev_field_defs: [first | rest]} = definition ->
            %{definition | dev_field_defs: [Map.put(first, field, 256) | rest]}
          end)

        assert Encode.encode(changed) == {:error, {:out_of_range, index, key, 256}}, "#{key}"
      end
    end
  end

  describe "edges" do
    setup %{activity: %{records: records, input: input}}, do: %{input: input, header: hd(records)}

    test "a header CRC of nil is written as 0, like a file CRC of nil", %{header: header} do
      assert {:ok, encoded} = Encode.encode([%{header | header_size: 14, crc: %FitCrc{crc: nil}}])
      assert binary_part(encoded, 12, 2) == <<0, 0>>
    end

    test "header values at the edge of what the decoder reads", %{header: header} do
      for {key, value, offset, bytes} <- [
            {:profile_ver, 0xFFFF, 2, <<0xFF, 0xFF>>},
            {:body_size, 0xFFFFFFFF, 4, <<0xFF, 0xFF, 0xFF, 0xFF>>}
          ] do
        assert {:ok, encoded} = Encode.encode([Map.put(header, key, value)])
        assert binary_part(encoded, offset, byte_size(bytes)) == bytes
      end
    end

    test "a header with extra bytes", %{header: header} do
      extra = <<0xAB, 0xCD>>

      assert {:ok, encoded} = Encode.encode([%{header | header_size: 16, extra: extra}])
      assert byte_size(encoded) == 16
      assert binary_part(encoded, 12, 4) == <<0, 0>> <> extra
    end

    test "a header layout that disagrees with its size", %{header: header} do
      for {changes, key, value} <- [
            {[crc: %FitCrc{crc: 5}], :header_size, 12},
            {[header_size: 20], :header_size, 20},
            {[header_size: 14, extra: <<1>>], :header_size, 14},
            {[header_size: 256, extra: :binary.copy(<<0>>, 242)], :header_size, 256},
            {[type_frame: ".FI"], :type_frame, ".FI"}
          ] do
        assert Encode.encode([struct!(header, changes)]) == {:error, {:out_of_range, 0, key, value}}
      end
    end

    test "reserved bit 4 and the developer flag of a data header are written", %{records: records, input: input} do
      index = Enum.find_index(records, &match?(%FitData{time_offset: nil}, &1))
      data = Enum.at(records, index)
      offset = data.__chunk__.offset

      for {change, bit} <- [{[reserved_bits: 0x10], 0x10}, {[is_developer_data: true], 0x20}] do
        assert {:ok, encoded} = Encode.encode(List.replace_at(records, index, struct!(data, change)))
        assert :binary.at(encoded, offset) == Bitwise.bor(:binary.at(input, offset), bit)
      end
    end

    test "reserved bit 4 of a definition header is written", %{records: records, input: input, header: header} do
      definition = Enum.find(records, &match?(%FitDefinition{}, &1))

      assert {:ok, encoded} = Encode.encode([header, %{definition | reserved_bits: 0x10}])
      assert :binary.at(encoded, 12) == Bitwise.bor(:binary.at(input, 12), 0x10)
    end

    test "a missing base type byte is the id of the base type", %{records: records, header: header} do
      %FitDefinition{field_defs: [first | rest]} = definition = Enum.find(records, &match?(%FitDefinition{}, &1))
      without_byte = %{definition | field_defs: [%{first | base_type_byte: nil} | rest]}

      assert Encode.encode([header, without_byte]) == Encode.encode([header, definition])
    end

    test "a definition equal but for its chunk is the active one", %{records: records, input: input} do
      stripped =
        Enum.map(records, fn
          %FitData{def_mesg: def_mesg} = data -> %{data | def_mesg: %{def_mesg | __chunk__: nil}}
          record -> record
        end)

      assert Encode.encode(stripped) == {:ok, input}
    end

    test "hand-built records need no developer flag", %{header: header} do
      definition = %FitDefinition{
        local_mesg_num: 0,
        global_mesg_num: 0,
        endian: :little,
        field_defs: [],
        dev_field_defs: []
      }

      data = %FitData{local_mesg_num: 0, def_mesg: definition, fields: []}

      assert {:ok, _binary} = Encode.encode([header, definition, data])
    end

    test "a data message without a definition struct", %{records: records} do
      index = Enum.find_index(records, &match?(%FitData{}, &1))
      data = Enum.at(records, index)

      assert Encode.encode(List.replace_at(records, index, %{data | def_mesg: nil})) ==
               {:error, {:definition_mismatch, index, data.local_mesg_num}}
    end

    test "field counts the definition cannot hold", %{records: records} do
      index = Enum.find_index(records, &match?(%FitDefinition{}, &1))
      %FitDefinition{field_defs: [first | _]} = definition = Enum.at(records, index)
      dev = %DevFieldDefinition{num: 0, size: 1, dev_data_index: 0}

      for {changes, key, value} <- [
            {[field_defs: List.duplicate(first, 256)], :field_count, 256},
            {[dev_field_defs: [dev]], :dev_field_count, 1},
            {[is_developer_data: true, dev_field_defs: List.duplicate(dev, 256)], :dev_field_count, 256}
          ] do
        changed = List.replace_at(records, index, struct!(definition, changes))

        assert Encode.encode(changed) == {:error, {:out_of_range, index, key, value}}
      end
    end

    test "a new file starts without definitions", %{records: records, header: header} do
      definition = Enum.find(records, &match?(%FitDefinition{}, &1))
      data = Enum.find(records, &match?(%FitData{}, &1))
      crc = List.last(records)

      assert Encode.encode([header, definition, data, crc, header, data]) ==
               {:error, {:definition_mismatch, 5, data.local_mesg_num}}
    end

    test "a compressed header cannot carry reserved bits or the developer flag", %{records: records} do
      index = Enum.find_index(records, &match?(%FitData{time_offset: nil}, &1))
      data = Enum.at(records, index)

      for {key, value, shown} <- [{:reserved_bits, 0x10, 0x10}, {:is_developer_data, true, 1}] do
        changed = struct!(data, [{key, value}, time_offset: 1, local_mesg_num: 0])

        assert Encode.encode(List.replace_at(records, index, changed)) == {:error, {:out_of_range, index, key, shown}}
      end
    end
  end

  # Sub-files as lists of records, each starting with its `FitHeader`.
  defp subfiles(records) do
    Enum.chunk_while(
      records,
      [],
      fn
        %FitHeader{} = header, [] -> {:cont, [header]}
        %FitHeader{} = header, acc -> {:cont, Enum.reverse(acc), [header]}
        record, acc -> {:cont, [record | acc]}
      end,
      fn
        [] -> {:cont, []}
        acc -> {:cont, Enum.reverse(acc), []}
      end
    )
  end

  # Offsets of the CRC bytes the decoder found not to match.
  defp mismatched_crc_offsets(records) do
    Enum.flat_map(subfiles(records), fn [%FitHeader{} | rest] ->
      case List.last(rest) do
        %FitCrc{matched: false, __chunk__: %{offset: offset}} -> [offset, offset + 1]
        _record -> []
      end
    end)
  end

  defp differing_offsets(left, right) do
    left
    |> :binary.bin_to_list()
    |> Enum.zip(:binary.bin_to_list(right))
    |> Enum.with_index()
    |> Enum.flat_map(fn
      {{byte, byte}, _offset} -> []
      {_bytes, offset} -> [offset]
    end)
  end

  # Applies `change` to the first definition-backed field with an integer raw value of a data
  # message with a normal header. Returns the record index, the original field and the changed records.
  defp change_field(records, change) do
    index =
      Enum.find_index(records, fn
        %FitData{time_offset: nil, fields: fields} -> Enum.any?(fields, &integer_field?/1)
        _record -> false
      end)

    %FitData{fields: fields} = data = Enum.at(records, index)
    position = Enum.find_index(fields, &integer_field?/1)
    fd = Enum.at(fields, position)
    changed = %{data | fields: List.replace_at(fields, position, change.(fd))}

    {index, fd, List.replace_at(records, index, changed)}
  end

  defp integer_field?(%{field_def: %FieldDefinition{field: field}, raw_value: raw_value}),
    do: field != nil and is_integer(raw_value)

  defp integer_field?(_field_data), do: false

  # Another small integer, which every integer base type can hold and none reads as invalid.
  defp new_value(1), do: 2
  defp new_value(_value), do: 1

  # The raw value of the field in the record at `index` that has the field definition of `original`.
  defp field_at(records, index, original) do
    %FitData{fields: fields} = Enum.at(records, index)
    Enum.find(fields, &(&1.field_def == original.field_def)).raw_value
  end

  defp update_field_def(%FitDefinition{field_defs: [first | rest]} = definition, key, value),
    do: %{definition | field_defs: [Map.put(first, key, value) | rest]}
end
