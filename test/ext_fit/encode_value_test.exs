defmodule ExtFit.Encode.ValueTest do
  use ExUnit.Case, async: true

  import Bitwise

  alias ExtFit.Decode
  alias ExtFit.Encode.Value
  alias ExtFit.Record.FitData
  alias ExtFit.Types
  alias ExtFit.Types.DevField
  alias ExtFit.Types.DevFieldDefinition
  alias ExtFit.Types.Field
  alias ExtFit.Types.FieldDefinition

  @endians [:little, :big]

  # name, size in bytes, the invalid sentinel as big-endian bytes
  @integers [
    {:enum, 1, <<0xFF>>},
    {:sint8, 1, <<0x7F>>},
    {:uint8, 1, <<0xFF>>},
    {:sint16, 2, <<0x7F, 0xFF>>},
    {:uint16, 2, <<0xFF, 0xFF>>},
    {:sint32, 4, <<0x7F, 0xFF, 0xFF, 0xFF>>},
    {:uint32, 4, <<0xFF, 0xFF, 0xFF, 0xFF>>},
    {:uint8z, 1, <<0>>},
    {:uint16z, 2, <<0, 0>>},
    {:uint32z, 4, <<0, 0, 0, 0>>},
    {:byte, 1, <<0xFF>>},
    {:sint64, 8, <<0x7F, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF>>},
    # The profile's invalid value of uint64 is 0, as for uint64z (the FIT SDK says all 0xFF).
    {:uint64, 8, <<0, 0, 0, 0, 0, 0, 0, 0>>},
    {:uint64z, 8, <<0, 0, 0, 0, 0, 0, 0, 0>>}
  ]

  @floats [
    {:float32, 4, <<0xFF, 0xFF, 0xFF, 0xFF>>},
    {:float64, 8, <<0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF>>}
  ]

  describe "integers" do
    test "roundtrip through the decoder, in both endians" do
      for {name, size, _sentinel} <- @integers, endian <- @endians, value <- valid_values(name, size) do
        field_def = field_def(name, size)

        assert {:ok, bytes} = Value.encode(value, field_def, endian)
        assert byte_size(bytes) == size, "#{name} #{endian} #{value}"
        assert Decode.read_field_raw_value(bytes, endian, field_def) == value, "#{name} #{endian} #{value}"
      end
    end

    test "writes the bytes of the endian" do
      assert Value.encode(0x0102, field_def(:uint16, 2), :little) == {:ok, <<2, 1>>}
      assert Value.encode(0x0102, field_def(:uint16, 2), :big) == {:ok, <<1, 2>>}
      assert Value.encode(-2, field_def(:sint16, 2), :little) == {:ok, <<0xFE, 0xFF>>}
      assert Value.encode(-2, field_def(:sint16, 2), :big) == {:ok, <<0xFF, 0xFE>>}
      assert Value.encode(-1, field_def(:sint64, 8), :big) == {:ok, <<-1::signed-64>>}
    end

    test "a value outside of the range is an error, not masked" do
      for {name, size, _sentinel} <- @integers, endian <- @endians do
        {min, max} = range(name, size)
        field_def = field_def(name, size)

        assert Value.encode(min - 1, field_def, endian) == {:error, :out_of_range}, "#{name} min - 1"
        assert Value.encode(max + 1, field_def, endian) == {:error, :out_of_range}, "#{name} max + 1"
      end
    end

    test "the sentinel value itself is written and reads back as nil" do
      field_def = field_def(:uint8, 1)

      assert Value.encode(255, field_def, :little) == {:ok, <<0xFF>>}
      assert Decode.read_field_raw_value(<<0xFF>>, :little, field_def) == nil
    end

    test "a value that is not an integer is a wrong type" do
      field_def = field_def(:uint8, 1)

      for value <- [1.5, 1.0, "1", :one, %{}, {1}] do
        assert Value.encode(value, field_def, :little) == {:error, :wrong_type}, inspect(value)
      end
    end
  end

  describe "floats" do
    test "roundtrip through the decoder, in both endians" do
      values = %{
        float32: [0.0, 1.5, -3.25, 3.4028234663852886e38, -3.4028234663852886e38],
        float64: [0.0, 1.5, -3.25, 1.0e300, -1.0e300, 5.0e-324]
      }

      for {name, size, _sentinel} <- @floats, endian <- @endians, value <- values[name] do
        field_def = field_def(name, size)

        assert {:ok, bytes} = Value.encode(value, field_def, endian)
        assert Decode.read_field_raw_value(bytes, endian, field_def) == value, "#{name} #{endian} #{value}"
      end
    end

    test "an integer is written as a float" do
      assert Value.encode(3, field_def(:float32, 4), :big) == Value.encode(3.0, field_def(:float32, 4), :big)
      assert Value.encode(3, field_def(:float64, 8), :little) == Value.encode(3.0, field_def(:float64, 8), :little)
    end

    test "a float32 is the nearest representable value, so the usual max and min literals fit" do
      for {value, expected} <- [
            {3.4028235e38, <<0x7F, 0x7F, 0xFF, 0xFF>>},
            {-3.4028235e38, <<0xFF, 0x7F, 0xFF, 0xFF>>},
            {1.17549435e-38, <<0x00, 0x80, 0x00, 0x00>>},
            {1.4e-45, <<0, 0, 0, 1>>},
            {1.0e-50, <<0, 0, 0, 0>>}
          ] do
        assert Value.encode(value, field_def(:float32, 4), :big) == {:ok, expected}, inspect(value)
        assert Value.encode(value, field_def(:float32, 4), :little) == {:ok, reverse(expected)}, inspect(value)
      end
    end

    test "a value the float cannot hold is out of range" do
      for value <- [3.5e38, -3.5e38, 3.4028236e38] do
        assert Value.encode(value, field_def(:float32, 4), :little) == {:error, :out_of_range}, inspect(value)
      end

      assert Value.encode(1.0e39, field_def(:float32, 4), :little) == {:error, :out_of_range}
      assert Value.encode(-1.0e39, field_def(:float32, 4), :big) == {:error, :out_of_range}
      assert Value.encode(10 ** 400, field_def(:float64, 8), :little) == {:error, :out_of_range}
    end

    test "a value that is not a number is a wrong type" do
      for value <- ["1.5", :one, [1.5]] do
        assert Value.encode(value, field_def(:float32, 4), :little) == {:error, :wrong_type}, inspect(value)
      end
    end
  end

  describe "nil" do
    test "is the invalid sentinel over the size, which reads back as nil" do
      for {name, size, sentinel} <- @integers ++ @floats, endian <- @endians do
        field_def = field_def(name, size)
        expected = if endian == :little, do: reverse(sentinel), else: sentinel

        assert Value.encode(nil, field_def, endian) == {:ok, expected}, "#{name} #{endian}"
        assert Decode.read_field_raw_value(expected, endian, field_def) == nil, "#{name} #{endian}"
      end
    end

    test "fills every slot of an array" do
      assert Value.encode(nil, field_def(:sint16, 6), :little) == {:ok, <<0xFF, 0x7F, 0xFF, 0x7F, 0xFF, 0x7F>>}
      assert Value.encode(nil, field_def(:uint16z, 4), :big) == {:ok, <<0, 0, 0, 0>>}
    end
  end

  describe "arrays" do
    test "roundtrip through the decoder, with nil slots" do
      field_def = field_def(:uint16, 8)

      for endian <- @endians, value <- [[1, 2, 3, 4], [1, nil, 3, nil], [nil, nil, nil, 65_534], [0, 0xFFFE, 7, 9]] do
        assert {:ok, bytes} = Value.encode(value, field_def, endian)
        assert byte_size(bytes) == 8
        assert Decode.read_field_raw_value(bytes, endian, field_def) == value
      end
    end

    test "missing elements are padded with the invalid sentinel" do
      assert Value.encode([1], field_def(:uint16, 6), :little) == {:ok, <<1, 0, 0xFF, 0xFF, 0xFF, 0xFF>>}
      assert Value.encode([1], field_def(:uint16z, 4), :big) == {:ok, <<0, 1, 0, 0>>}
      assert Value.encode([], field_def(:sint8, 3), :little) == {:ok, <<0x7F, 0x7F, 0x7F>>}
    end

    test "nil elements are the sentinel" do
      assert Value.encode([nil, 2, nil], field_def(:uint8, 3), :little) == {:ok, <<0xFF, 2, 0xFF>>}
    end

    test "more elements than slots" do
      assert Value.encode([1, 2, 3], field_def(:uint16, 4), :little) == {:error, :too_many_elements}
      assert Value.encode([1, 2, 3], field_def(:uint8, 2), :big) == {:error, :too_many_elements}
    end

    test "an element outside of the range or of the wrong type" do
      assert Value.encode([1, 256], field_def(:uint8, 2), :little) == {:error, :out_of_range}
      assert Value.encode([1, "2"], field_def(:uint8, 2), :little) == {:error, :wrong_type}
      assert Value.encode([1, 1.5], field_def(:uint8, 2), :little) == {:error, :wrong_type}
    end

    test "byte arrays are lists of integers" do
      field_def = field_def(:byte, 4)

      assert Value.encode([1, 2, 255, 0], field_def, :little) == {:ok, <<1, 2, 255, 0>>}
      assert Decode.read_field_raw_value(<<1, 2, 255, 0>>, :little, field_def) == [1, 2, 255, 0]
      assert Value.encode([1, 2, 3, 4, 5], field_def, :little) == {:error, :too_many_elements}
    end

    test "floats in arrays" do
      field_def = field_def(:float32, 8)

      assert {:ok, bytes} = Value.encode([1.5, nil], field_def, :big)
      assert bytes == <<1.5::float-32, 0xFF, 0xFF, 0xFF, 0xFF>>
      assert Decode.read_field_raw_value(bytes, :big, field_def) == [1.5, nil]
    end

    test "a field marked as an array of one slot takes a list" do
      field_def = field_def(:uint16, 2, true)

      assert Value.encode([5], field_def, :little) == {:ok, <<5, 0>>}
      assert Decode.read_field_raw_value(<<5, 0>>, :little, field_def) == [5]
      assert Value.encode([5, 6], field_def, :little) == {:error, :too_many_elements}
      assert Value.encode(5, field_def, :little) == {:error, :wrong_type}
    end

    test "the shape of the field decides between a scalar and a list" do
      assert Value.encode(1, field_def(:uint16, 4), :little) == {:error, :wrong_type}
      assert Value.encode([1], field_def(:uint16, 2), :little) == {:error, :wrong_type}
      assert Value.encode([1], field_def(:uint16, 2, false), :little) == {:error, :wrong_type}
    end

    test "a field of an unknown profile message takes a list as well" do
      field_def = %FieldDefinition{num: 250, base_type: Types.base_type_by_name(:uint8), size: 2, field: nil}

      assert Value.encode([1, 2], field_def, :little) == {:ok, <<1, 2>>}
    end
  end

  describe "strings" do
    test "a string is NUL-padded to the size" do
      assert Value.encode("ab", field_def(:string, 8), :little) == {:ok, "ab" <> <<0, 0, 0, 0, 0, 0>>}
      assert Value.encode("ab", field_def(:string, 3), :big) == {:ok, <<"ab", 0>>}
    end

    test "a string that fills the size gets no terminator" do
      field_def = field_def(:string, 4)

      assert Value.encode("abcd", field_def, :little) == {:ok, "abcd"}
      assert Decode.read_field_raw_value("abcd", :little, field_def) == "abcd"
    end

    test "the size is in bytes" do
      assert Value.encode("é", field_def(:string, 2), :little) == {:ok, "é"}
      assert Value.encode("é", field_def(:string, 1), :little) == {:error, :too_long}
    end

    test "a string longer than the size" do
      assert Value.encode("abcde", field_def(:string, 4), :little) == {:error, :too_long}
    end

    test "a list of strings is NUL-joined" do
      assert Value.encode(["ab", "cd"], field_def(:string, 8), :little) == {:ok, <<"ab", 0, "cd", 0, 0, 0>>}
      assert Value.encode(["ab", "cd"], field_def(:string, 5), :big) == {:ok, <<"ab", 0, "cd">>}
      assert Value.encode(["ab", "cd"], field_def(:string, 4), :big) == {:error, :too_long}
    end

    test "[], an empty string and nil are the empty string" do
      for value <- [[], "", nil] do
        assert Value.encode(value, field_def(:string, 3), :little) == {:ok, <<0, 0, 0>>}, inspect(value)
      end
    end

    test "roundtrip through the decoder" do
      field_def = field_def(:string, 6)

      assert {:ok, bytes} = Value.encode("Garmin", field_def, :big)
      assert Decode.read_field_raw_value(bytes, :big, field_def) == "Garmin"
    end

    test "anything but binaries is a wrong type" do
      for value <- [1, 1.5, :ab, [1], ["ab", nil], [["ab"]]] do
        assert Value.encode(value, field_def(:string, 8), :little) == {:error, :wrong_type}, inspect(value)
      end
    end
  end

  describe "field definitions" do
    test "a developer field uses its base type" do
      field_def = %DevFieldDefinition{
        num: 0,
        dev_data_index: 0,
        base_type: Types.base_type_by_name(:sint16),
        size: 4,
        field: %DevField{dev_data_index: 0, num: 0, type: Types.base_type_by_name(:sint16)}
      }

      assert {:ok, bytes} = Value.encode([-5, nil], field_def, :big)
      assert bytes == <<0xFF, 0xFB, 0x7F, 0xFF>>
      assert Decode.read_field_raw_value(bytes, :big, field_def) == [-5, nil]
    end

    test "a size that is not a multiple of the base type is a wrong type" do
      assert Value.encode(1, field_def(:uint16, 3), :little) == {:error, :wrong_type}
      assert Value.encode(nil, field_def(:uint16, 3), :little) == {:error, :wrong_type}
    end
  end

  describe "decoded fixtures" do
    test "every field with a known profile field is encoded back to its bytes" do
      fields =
        for %{records: records} <- ExtFit.Fixtures.decoded(),
            %FitData{def_mesg: %{endian: endian}, fields: fields} <- records,
            fd <- fields,
            match?(%type{} when type in [FieldDefinition, DevFieldDefinition], fd.field_def),
            fd.field_def.field != nil,
            do: {endian, fd}

      assert length(fields) > 1000
      assert Enum.any?(fields, fn {_endian, fd} -> is_list(fd.raw_value) end)
      assert Enum.any?(fields, fn {_endian, fd} -> fd.raw_value == nil end)
      assert Enum.any?(fields, fn {_endian, fd} -> is_float(fd.raw_value) end)

      strings =
        for {_endian, fd} = field <- fields,
            fd.field_def.base_type.name == :string,
            only_nul_after_text?(fd.bytes),
            do: field

      assert strings != []

      # The decoder reads a string up to its first NUL, so the bytes after it are not in the value.
      comparable = Enum.filter(fields, fn {_endian, fd} -> fd.field_def.base_type.name != :string end) ++ strings

      mismatches =
        for {endian, fd} <- comparable, Value.encode(fd.raw_value, fd.field_def, endian) != {:ok, fd.bytes} do
          {fd.field_def.num, fd.field_def.base_type.name, fd.raw_value, fd.bytes}
        end

      assert Enum.take(mismatches, 10) == []
    end
  end

  defp field_def(name, size, array \\ false) do
    %FieldDefinition{
      num: 1,
      base_type: Types.base_type_by_name(name),
      size: size,
      field: %Field{name: "field", num: 1, array: array}
    }
  end

  defp range(name, size) when name in [:sint8, :sint16, :sint32, :sint64],
    do: {-(1 <<< (size * 8 - 1)), (1 <<< (size * 8 - 1)) - 1}

  defp range(_name, size), do: {0, (1 <<< (size * 8)) - 1}

  # The values that read back as themselves: the invalid sentinel reads as nil.
  defp valid_values(name, size) do
    {min, max} = range(name, size)
    invalid = Types.base_type_by_name(name).invalid

    [min, min + 1, div(min + max, 2), max - 1, max]
    |> Enum.uniq()
    |> Enum.reject(&(&1 == invalid))
    # The decoder reads sint8 as an unsigned byte (decode.ex `read_single_value`), so a negative one doesn't come back.
    |> Enum.reject(&(name == :sint8 and &1 < 0))
  end

  defp reverse(binary), do: binary |> :binary.bin_to_list() |> Enum.reverse() |> :binary.list_to_bin()

  defp only_nul_after_text?(bytes) do
    case :binary.split(bytes, <<0>>) do
      [_text] -> true
      [_text, rest] -> String.replace(rest, <<0>>, "") == ""
    end
  end
end
