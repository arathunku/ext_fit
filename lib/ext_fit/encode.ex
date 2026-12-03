defmodule ExtFit.Encode do
  @moduledoc """
  Encodes the records of `ExtFit.Decode` back into a FIT binary.

  Every file that `ExtFit.Decode.decode/1` returns `{:ok, records}` for encodes back to the
  exact input bytes, quirks included: the encoder writes the stored header, CRC values and
  the field bytes the decoder kept in `ExtFit.Types.FieldData`'s `:bytes`.

  See `encode/2` for details.

  ## Examples

      iex> input = File.read!("test/support/files/Activity.fit")
      iex> {:ok, records} = ExtFit.Decode.decode(input)
      iex> ExtFit.Encode.encode(records) == {:ok, input}
      true

  """

  import Bitwise

  alias ExtFit.CRC
  alias ExtFit.Decode
  alias ExtFit.Encode.Value
  alias ExtFit.Record
  alias ExtFit.Record.FitCrc
  alias ExtFit.Record.FitData
  alias ExtFit.Record.FitDefinition
  alias ExtFit.Record.FitHeader
  alias ExtFit.Types.DevFieldDefinition
  alias ExtFit.Types.FieldData
  alias ExtFit.Types.FieldDefinition

  @body_sizes 0..0xFFFFFFFF

  @doc "See `encode/2` for details. `encode!` raises an `ArgumentError` in case encoding fails."
  @spec encode!([Record.t()], keyword()) :: binary()
  def encode!(records, opts \\ []) do
    case encode(records, opts) do
      {:ok, binary} -> binary
      {:error, reason} -> raise ArgumentError, "cannot encode records: #{inspect(reason)}"
    end
  end

  @doc """
  Encodes `records` into a FIT binary.

  Records are walked once, in order. A `FitHeader` starts a file and a `FitCrc` closes it, so
  chained files are encoded one after the other. Every other record must sit inside a file.
  A `FitData` must carry the `FitDefinition` that is currently active for its local message
  number, and its definition-backed fields (`ExtFit.Types.FieldData` whose `:field_def` is a
  `FieldDefinition` or `DevFieldDefinition`) are matched to the definition by position.
  Expanded components and the compressed-header timestamp are skipped.

  Each field is written from its kept `:bytes`, which must have the definition's size and must
  still decode to the field's `:raw_value`. A field without kept `:bytes` is written from its
  `:raw_value`: `nil` is the base type's invalid value, an array gets one element per slot with
  missing ones padded with the invalid value, and a string is NUL-padded to the field size. The
  encoder never truncates, masks or guesses: what it cannot reproduce is an error. `index` is the
  position of the record in `records`:

    - `{:record_outside_file, index}` - a definition, data or CRC record outside a file
    - `{:definition_mismatch, index, local_mesg_num}` - the definition of a data message is not
      the active one
    - `{:field_count_mismatch, index, expected, got}` - the definition-backed fields of a data
      message do not match the definition's field count
    - `{:stale_field_bytes, index, field_num}` - the kept bytes no longer decode to the `:raw_value`
    - `{:invalid_field_value, index, field_num, reason}` - the `:raw_value` of a field without
      kept bytes does not fit its definition. `reason` is `:out_of_range`, `:wrong_type`,
      `:too_many_elements` or `:too_long`
    - `{:field_size_mismatch, index, field_num, expected, got}` - the kept bytes are not of the
      size of the field definition
    - `{:invalid_local_mesg_num, index, local_mesg_num}` - more than 15 (3 for a compressed
      header)
    - `{:out_of_range, index, key, value}` - a value the bytes of the file cannot hold. `key` is a
      header field (`:header_size`, `:proto_ver`, `:profile_ver`, `:body_size`, `:crc`), a header
      bit field (`:reserved_bits`, `:time_offset`) or a definition field (`:global_mesg_num`,
      `:field_count`, `:field_num`, `:field_size`, `:base_type_byte`, `:dev_field_count`,
      `:dev_field_num`, `:dev_field_size`, `:dev_data_index`), or a compressed header with
      `:reserved_bits` or `:is_developer_data` set (reported as `1`). `:header_size` must match
      the header (12 without CRC, else 14 plus the length of `:extra`), `:type_frame` must be
      4 bytes, `:dev_field_count` must be 0 without `:is_developer_data`, and `:crc` is also the
      key of a `FitCrc` record.

  Records that went through `ExtFit.Processor`s encode when the processors changed only
  `:value`, `:units` and `:value_label`. A processor must leave the definitions, `:raw_value`,
  `:bytes`, `:field_def` and the order of the fields untouched, otherwise `encode/2` returns
  `:definition_mismatch` or `:stale_field_bytes`.

  ## Options

    - `checksums: :preserve` (default) writes the `:body_size`, the header CRC and the file CRC
      the records carry.
    - `checksums: :recompute` derives them from the bytes it writes, for edited records. Per
      file: `:body_size` is the size of the encoded records between the header and the CRC, the
      header CRC is the CRC of the first 12 header bytes (when the header has a stored CRC other
      than zero, a missing or zero one stays 0 as it was not computed) and the file CRC is the CRC
      of the encoded header and records. A file without a `FitCrc` record still gets none.
    - `field_bytes: :prefer` (default) writes the kept `:bytes` of a field when it has them.
    - `field_bytes: :ignore` writes every field from its `:raw_value`, whatever `:bytes` it
      carries. It is a test instrument: it shows which fields the typed encoding can't reproduce.

  An unknown option, or a `:checksums` or `:field_bytes` value that is not listed, raises an
  `ArgumentError`. Records that are not valid struct shapes raise too (for example an `:endian`
  other than `:little` or `:big`, or `:bytes` that are not a binary), instead of returning an
  error.
  """
  @spec encode([Record.t()], keyword()) :: {:ok, binary()} | {:error, term()}
  def encode(records, opts \\ []) when is_list(records) do
    options = options!(opts)

    records
    |> Enum.with_index()
    |> Enum.reduce_while({[], nil}, fn {record, index}, {iodata, file} ->
      case encode_record(record, index, file, options) do
        {:ok, encoded, file} -> {:cont, {[encoded | iodata], file}}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
    |> case do
      {:error, _reason} = error -> error
      {iodata, file} -> finish(iodata, file, options.checksums)
    end
  end

  defp options!(opts) do
    opts = Keyword.validate!(opts, checksums: :preserve, field_bytes: :prefer)

    %{
      checksums: option!(opts, :checksums, [:preserve, :recompute]),
      field_bytes: option!(opts, :field_bytes, [:prefer, :ignore])
    }
  end

  defp option!(opts, key, allowed) do
    value = Keyword.fetch!(opts, key)

    if value in allowed do
      value
    else
      raise ArgumentError,
            "expected #{inspect(key)} to be #{Enum.map_join(allowed, " or ", &inspect/1)}, got: #{inspect(value)}"
    end
  end

  defp finish(iodata, file, checksums) do
    with {:ok, encoded} <- close_file(file, nil, checksums) do
      {:ok, [encoded | iodata] |> Enum.reverse() |> IO.iodata_to_binary()}
    end
  end

  # The current file is `nil` outside of a file, else `%{header: header, index: index, body: body,
  # definitions: definitions}`. `body` is the reversed iodata of its encoded records and
  # `definitions` maps the local message number to its active `FitDefinition`. The header is
  # written when the file closes, once the size of the body is known.
  defp encode_record(%FitHeader{} = header, index, file, %{checksums: checksums}) do
    with {:ok, closed} <- close_file(file, nil, checksums),
         :ok <- check_header(header, index, checksums) do
      {:ok, closed, %{header: header, index: index, body: [], definitions: %{}}}
    end
  end

  defp encode_record(_record, index, nil, _options), do: {:error, {:record_outside_file, index}}

  defp encode_record(%FitCrc{} = crc, index, file, %{checksums: checksums}) do
    with {:ok, closed} <- close_file(file, {crc, index}, checksums) do
      {:ok, closed, nil}
    end
  end

  defp encode_record(%FitDefinition{} = definition, index, %{definitions: definitions, body: body} = file, _options) do
    with {:ok, encoded} <- encode_definition(definition, index) do
      definitions = Map.put(definitions, definition.local_mesg_num, definition)
      {:ok, [], %{file | body: [encoded | body], definitions: definitions}}
    end
  end

  defp encode_record(%FitData{} = data, index, %{definitions: definitions, body: body} = file, %{
         field_bytes: field_bytes
       }) do
    with {:ok, encoded} <- encode_data(data, index, definitions, field_bytes) do
      {:ok, [], %{file | body: [encoded | body]}}
    end
  end

  defp close_file(nil, _crc, _checksums), do: {:ok, []}

  defp close_file(%{header: header, index: index, body: body}, crc, checksums) do
    body = Enum.reverse(body)
    recomputed_body_size = IO.iodata_length(body)

    with :ok <- check_recomputed_body_size(index, recomputed_body_size, checksums),
         header_bytes = encode_header(header, recomputed_body_size, checksums),
         {:ok, trailer} <- encode_file_crc(crc, [header_bytes, body], checksums) do
      {:ok, [header_bytes, body, trailer]}
    end
  end

  # What the header stores is checked when it arrives; the values that are recomputed when the file closes.
  defp check_header(%FitHeader{} = header, index, checksums) do
    stored =
      if checksums == :preserve,
        do: [{:body_size, header.body_size, @body_sizes}, {:crc, stored_header_crc(header), 0..0xFFFF}],
        else: []

    with :ok <- check_type_frame(index, header.type_frame) do
      check_ranges(
        index,
        [
          {:header_size, header.header_size, 0..255},
          {:header_size, header.header_size, header_sizes(header)},
          {:proto_ver, header.proto_ver, 0..255},
          {:profile_ver, header.profile_ver, 0..0xFFFF}
        ] ++ stored
      )
    end
  end

  defp check_recomputed_body_size(index, body_size, :recompute),
    do: check_ranges(index, [{:body_size, body_size, @body_sizes}])

  defp check_recomputed_body_size(_index, _body_size, :preserve), do: :ok

  defp encode_header(%FitHeader{} = header, recomputed_body_size, checksums) do
    body_size = if checksums == :recompute, do: recomputed_body_size, else: header.body_size

    first_12 = [
      <<header.header_size, header.proto_ver, header.profile_ver::little-16, body_size::little-32>>,
      header.type_frame
    ]

    crc = header_crc(header, first_12, checksums)

    [first_12, if(header.header_size >= 14, do: [<<crc::little-16>>, header.extra], else: [])]
  end

  defp encode_file_crc(nil, _encoded, _checksums), do: {:ok, []}
  defp encode_file_crc({_crc, _index}, encoded, :recompute), do: {:ok, <<CRC.crc(encoded)::little-16>>}

  defp encode_file_crc({%FitCrc{crc: crc}, index}, _encoded, :preserve) do
    crc = crc || 0

    with :ok <- check_ranges(index, [{:crc, crc, 0..0xFFFF}]) do
      {:ok, <<crc::little-16>>}
    end
  end

  defp encode_definition(%FitDefinition{} = definition, index) do
    dev_field_defs = definition.dev_field_defs

    with :ok <- check_local(index, definition.local_mesg_num, 15),
         :ok <- check_ranges(index, definition_ranges(definition)) do
      encoded = [
        <<0x40 ||| dev_flag(definition) ||| definition.reserved_bits ||| definition.local_mesg_num, 0>>,
        architecture(definition.endian),
        u16(definition.global_mesg_num, definition.endian),
        length(definition.field_defs),
        Enum.map(definition.field_defs, &<<&1.num, &1.size, base_type_byte(&1)>>),
        if(definition.is_developer_data,
          do: [length(dev_field_defs), Enum.map(dev_field_defs, &<<&1.num, &1.size, &1.dev_data_index>>)],
          else: []
        )
      ]

      {:ok, encoded}
    end
  end

  defp encode_data(%FitData{} = data, index, definitions, field_bytes) do
    with {:ok, header_byte} <- data_header_byte(data, index),
         {:ok, definition} <- active_definition(data, index, definitions),
         {:ok, payloads} <- payloads(data, definition, index, field_bytes) do
      {:ok, [header_byte, payloads]}
    end
  end

  defp check_type_frame(_index, type_frame) when is_binary(type_frame) and byte_size(type_frame) == 4, do: :ok
  defp check_type_frame(index, type_frame), do: {:error, {:out_of_range, index, :type_frame, type_frame}}

  # The header size must say how many bytes the header has: 12 without a CRC, else 14 and the extra bytes.
  defp header_sizes(%FitHeader{extra: extra}) when extra != <<>>, do: [14 + byte_size(extra)]
  defp header_sizes(%FitHeader{crc: nil}), do: [12, 14]
  defp header_sizes(%FitHeader{}), do: [14]

  # A missing or zero header CRC was not computed, so it stays 0 also when recomputing.
  defp header_crc(%FitHeader{} = header, first_12, :recompute) do
    if stored_header_crc(header) == 0, do: 0, else: CRC.crc(first_12)
  end

  defp header_crc(%FitHeader{} = header, _first_12, :preserve), do: stored_header_crc(header)

  # Like the CRC of a `FitCrc`, a missing CRC value is 0.
  defp stored_header_crc(%FitHeader{crc: %FitCrc{crc: crc}}), do: crc || 0
  defp stored_header_crc(%FitHeader{crc: nil}), do: 0

  defp definition_ranges(%FitDefinition{dev_field_defs: dev_field_defs} = definition) do
    dev_field_counts = if definition.is_developer_data, do: 0..255, else: [0]

    [
      {:reserved_bits, definition.reserved_bits, [0, 0x10]},
      {:global_mesg_num, definition.global_mesg_num, 0..0xFFFF},
      {:field_count, length(definition.field_defs), 0..255},
      {:dev_field_count, length(dev_field_defs), dev_field_counts}
    ] ++
      Enum.flat_map(definition.field_defs, fn field_def ->
        [
          {:field_num, field_def.num, 0..255},
          {:field_size, field_def.size, 0..255},
          {:base_type_byte, base_type_byte(field_def), 0..255}
        ]
      end) ++
      Enum.flat_map(dev_field_defs, fn field_def ->
        [
          {:dev_field_num, field_def.num, 0..255},
          {:dev_field_size, field_def.size, 0..255},
          {:dev_data_index, field_def.dev_data_index, 0..255}
        ]
      end)
  end

  defp base_type_byte(%FieldDefinition{base_type_byte: nil, base_type: base_type}), do: base_type.id
  defp base_type_byte(%FieldDefinition{base_type_byte: base_type_byte}), do: base_type_byte

  defp data_header_byte(%FitData{time_offset: nil} = data, index) do
    with :ok <- check_local(index, data.local_mesg_num, 15),
         :ok <- check_ranges(index, [{:reserved_bits, data.reserved_bits, [0, 0x10]}]) do
      {:ok, <<dev_flag(data) ||| data.reserved_bits ||| data.local_mesg_num>>}
    end
  end

  defp data_header_byte(%FitData{time_offset: time_offset} = data, index) do
    with :ok <- check_local(index, data.local_mesg_num, 3),
         :ok <-
           check_ranges(index, [
             {:time_offset, time_offset, 0..31},
             {:reserved_bits, data.reserved_bits, [0]},
             {:is_developer_data, if(data.is_developer_data, do: 1, else: 0), [0]}
           ]) do
      {:ok, <<0x80 ||| data.local_mesg_num <<< 5 ||| time_offset>>}
    end
  end

  defp active_definition(%FitData{def_mesg: def_mesg, local_mesg_num: local_mesg_num}, index, definitions) do
    with {:ok, active} <- Map.fetch(definitions, local_mesg_num),
         true <- same_definition?(def_mesg, active) do
      {:ok, active}
    else
      _no_match -> {:error, {:definition_mismatch, index, local_mesg_num}}
    end
  end

  # The chunk only says where the definition was read from.
  defp same_definition?(definition, definition), do: true

  defp same_definition?(%FitDefinition{} = left, %FitDefinition{} = right),
    do: %{left | __chunk__: nil} == %{right | __chunk__: nil}

  defp same_definition?(_left, _right), do: false

  defp payloads(%FitData{fields: fields}, %FitDefinition{} = definition, index, field_bytes) do
    field_defs = definition.field_defs ++ definition.dev_field_defs
    backed = Enum.filter(fields, &definition_backed?/1)

    if length(backed) == length(field_defs) do
      backed
      |> Enum.zip(field_defs)
      |> Enum.reduce_while({:ok, []}, fn {field_data, field_def}, {:ok, payloads} ->
        case payload(field_data, field_def, definition.endian, index, field_bytes) do
          {:ok, bytes} -> {:cont, {:ok, [payloads, bytes]}}
          {:error, _reason} = error -> {:halt, error}
        end
      end)
    else
      {:error, {:field_count_mismatch, index, length(field_defs), length(backed)}}
    end
  end

  defp definition_backed?(%FieldData{field_def: %type{}}) when type in [FieldDefinition, DevFieldDefinition], do: true
  defp definition_backed?(_field_data), do: false

  defp payload(%FieldData{bytes: bytes} = field_data, field_def, endian, index, field_bytes)
       when field_bytes == :ignore or bytes == nil do
    case Value.encode(field_data.raw_value, field_def, endian) do
      {:ok, _bytes} = ok -> ok
      {:error, reason} -> {:error, {:invalid_field_value, index, field_def.num, reason}}
    end
  end

  defp payload(%FieldData{bytes: bytes} = field_data, field_def, endian, index, :prefer) do
    cond do
      byte_size(bytes) != field_def.size ->
        {:error, {:field_size_mismatch, index, field_def.num, field_def.size, byte_size(bytes)}}

      Decode.read_field_raw_value(bytes, endian, field_def) != field_data.raw_value ->
        {:error, {:stale_field_bytes, index, field_def.num}}

      true ->
        {:ok, bytes}
    end
  end

  defp check_local(_index, local_mesg_num, max) when local_mesg_num in 0..max//1, do: :ok
  defp check_local(index, local_mesg_num, _max), do: {:error, {:invalid_local_mesg_num, index, local_mesg_num}}

  defp check_ranges(index, ranges) do
    Enum.find_value(ranges, :ok, fn {key, value, allowed} ->
      if !(is_integer(value) and value in allowed), do: {:error, {:out_of_range, index, key, value}}
    end)
  end

  defp dev_flag(%{is_developer_data: true}), do: 0x20
  defp dev_flag(%{is_developer_data: false}), do: 0

  defp architecture(:little), do: 0
  defp architecture(:big), do: 1

  defp u16(value, :little), do: <<value::little-16>>
  defp u16(value, :big), do: <<value::big-16>>
end
