defmodule ExtFit.Encode.Value do
  @moduledoc false

  # Encodes the `:raw_value` of an `ExtFit.Types.FieldData` into the bytes of its field definition,
  # which the decoder reads back as that value (`ExtFit.Decode.read_field_raw_value/3`). `nil` is
  # the invalid sentinel of the base type. Nothing is truncated or masked: what the bytes cannot
  # hold is an error.
  #
  # - A float is rounded to the nearest representable value, it is not truncated: a float32 loses
  #   precision and a tiny value becomes 0.0. Only a value that rounds to infinity is an error.
  # - A value equal to the invalid sentinel of its base type is written as is and reads back as
  #   `nil`, as in FIT.
  # - A list of strings is written NUL-joined, the decoder reads back only the first string.

  import Bitwise

  @type reason :: :too_long | :too_many_elements | :wrong_type | :out_of_range

  @signed ~w(sint8 sint16 sint32 sint64)a
  @floats ~w(float32 float64)a

  @doc """
  `field_def` is a `FieldDefinition` or `DevFieldDefinition`, `endian` the one of the definition.
  A field is an array when its profile field is one or when it has more than one slot
  (`size` divided by the size of the base type), else a scalar.
  """
  @spec encode(term(), struct(), :little | :big) :: {:ok, binary()} | {:error, reason()}
  def encode(raw_value, %{base_type: %{name: :string}, size: size}, _endian), do: encode_string(raw_value, size)

  def encode(raw_value, %{base_type: base_type, size: size} = field_def, endian) do
    slots = div(size, base_type.size)

    cond do
      rem(size, base_type.size) != 0 -> {:error, :wrong_type}
      raw_value == nil -> {:ok, IO.iodata_to_binary(List.duplicate(sentinel(base_type, endian), slots))}
      array?(field_def, slots) -> encode_array(raw_value, slots, base_type, endian)
      slots == 1 -> encode_element(raw_value, base_type, endian)
      true -> {:error, :wrong_type}
    end
  end

  defp array?(%{field: %{array: true}}, _slots), do: true
  defp array?(_field_def, slots), do: slots > 1

  defp encode_array(values, slots, base_type, endian) when is_list(values) do
    if length(values) > slots do
      {:error, :too_many_elements}
    else
      padding = List.duplicate(nil, slots - length(values))

      values
      |> Enum.concat(padding)
      |> Enum.reduce_while({:ok, []}, fn value, {:ok, encoded} ->
        case encode_element(value, base_type, endian) do
          {:ok, bytes} -> {:cont, {:ok, [encoded, bytes]}}
          {:error, _reason} = error -> {:halt, error}
        end
      end)
      |> case do
        {:ok, elements} -> {:ok, IO.iodata_to_binary(elements)}
        {:error, _reason} = error -> error
      end
    end
  end

  defp encode_array(_value, _slots, _base_type, _endian), do: {:error, :wrong_type}

  defp encode_element(nil, base_type, endian), do: {:ok, sentinel(base_type, endian)}

  # The BEAM packs a float32 that is too large as infinity, a float64 or an integer too large raises.
  defp encode_element(value, %{name: name, size: size}, endian) when name in @floats and is_number(value) do
    bits = size * 8

    if infinity?(pack_float(value, bits, :big)),
      do: {:error, :out_of_range},
      else: {:ok, pack_float(value, bits, endian)}
  rescue
    ArgumentError -> {:error, :out_of_range}
  end

  defp encode_element(value, %{name: name, size: size}, endian) when name not in @floats and is_integer(value) do
    bits = size * 8
    {min, max} = if name in @signed, do: {-(1 <<< (bits - 1)), (1 <<< (bits - 1)) - 1}, else: {0, (1 <<< bits) - 1}

    if value in min..max//1, do: {:ok, pack_int(value, bits, endian)}, else: {:error, :out_of_range}
  end

  defp encode_element(_value, _base_type, _endian), do: {:error, :wrong_type}

  defp sentinel(%{invalid: invalid, size: size}, endian), do: pack_int(invalid, size * 8, endian)

  defp pack_int(value, bits, :little), do: <<value::integer-size(bits)-little>>
  defp pack_int(value, bits, :big), do: <<value::integer-size(bits)-big>>

  defp pack_float(value, bits, :little), do: <<value::float-size(bits)-little>>
  defp pack_float(value, bits, :big), do: <<value::float-size(bits)-big>>

  defp infinity?(<<_sign::1, 0xFF::8, _fraction::23>>), do: true
  defp infinity?(<<_sign::1, 0x7FF::11, _fraction::52>>), do: true
  defp infinity?(_packed), do: false

  defp encode_string(nil, size), do: pad_string("", size)
  defp encode_string(string, size) when is_binary(string), do: pad_string(string, size)

  defp encode_string(strings, size) when is_list(strings) do
    if Enum.all?(strings, &is_binary/1), do: pad_string(Enum.join(strings, <<0>>), size), else: {:error, :wrong_type}
  end

  defp encode_string(_value, _size), do: {:error, :wrong_type}

  defp pad_string(string, size) when byte_size(string) > size, do: {:error, :too_long}
  defp pad_string(string, size), do: {:ok, <<string::binary, 0::size((size - byte_size(string)) * 8)>>}
end
