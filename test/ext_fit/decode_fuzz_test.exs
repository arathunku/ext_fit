defmodule ExtFit.DecodeFuzzTest do
  use ExUnit.Case, async: true

  alias ExtFit.Decode
  alias ExtFit.DecodeError
  alias ExtFit.Record.FitData

  @moduletag :capture_log

  @files ExtFit.Fixtures.dir()

  # By fixture size: `{up to bytes, flipped variants, record boundaries to truncate at}`. Each variant or
  # truncation decodes the whole input (or a prefix), so a large fixture gets few and a small one many.
  # A small fixture is cut at every boundary, a larger one at boundaries sampled evenly.
  @tiers [{6_000, 50, :all}, {60_000, 4, 4}, {:infinity, 1, 1}]

  for path <- ExtFit.Fixtures.paths() do
    name = Path.relative_to(path, @files)

    test "#{name} neither decode/2 nor stream/2 raises on flipped bytes or truncation" do
      :rand.seed(:exsss, {1, 2, :erlang.phash2(unquote(name))})
      input = File.read!(unquote(path))

      failures =
        Enum.flat_map(flips(input) ++ truncations(input), fn {label, corrupted} ->
          check(unquote(name), label, corrupted)
        end)

      assert failures == []
    end
  end

  test "random binaries of length 0..64 neither raise in decode/2 nor in stream/2" do
    :rand.seed(:exsss, {3, 2, 1})

    failures =
      for _ <- 1..500,
          length = :rand.uniform(65) - 1,
          input = :rand.bytes(length),
          failure <- check("random", "random binary", input) do
        failure
      end

    assert failures == []
  end

  describe "hand-built corruptions" do
    test "a string with invalid UTF-8 bytes keeps the valid ones and the raw bytes" do
      input = file_id(<<0xD7, ?a, ?b, 0>>, <<0, 0, 0, 0>>)
      name = field(input, :product_name)

      assert {name.value, name.bytes} == {"ab", <<0xD7, ?a, ?b, 0>>}
      assert {:ok, records} = Decode.decode(input)
      assert ExtFit.Encode.encode!(records) == input
    end

    test "a string of only invalid UTF-8 bytes is invalid" do
      name = field(file_id(<<0xD7, 0xFF, 0, 0>>, <<0, 0, 0, 0>>), :product_name)

      assert {name.raw_value, name.value} == {nil, nil}
    end

    test "a timestamp declared as several uint32 anchors the next compressed timestamp on its last element" do
      input =
        framed(
          <<0x40, 0, 0, 20::little-16, 1, 253, 8, 0x86>> <>
            <<0x00, 100::little-32, 200::little-32>> <>
            <<0x41, 0, 0, 20::little-16, 1, 3, 1, 0x02>> <>
            <<0xA3, 70>>
        )

      assert {:ok, records} = Decode.decode(input)
      assert %{fields: fields} = records |> Enum.filter(&match?(%FitData{}, &1)) |> List.last()
      assert Enum.find(fields, &(&1.field.name == :timestamp)).value == DateTime.from_unix!(631_065_600 + 227)
    end

    test "a timestamp skipped by :only anchors the next compressed timestamp on its last element" do
      # the timestamp is on an event (global message 21) that `only` skips, the compressed one on a record
      input =
        framed(
          <<0x40, 0, 0, 21::little-16, 1, 253, 8, 0x86>> <>
            <<0x00, 100::little-32, 200::little-32>> <>
            <<0x41, 0, 0, 20::little-16, 1, 3, 1, 0x02>> <>
            <<0xA3, 70>>
        )

      assert [%FitData{fields: fields}] = Enum.to_list(Decode.stream(input, only: [:record]))
      assert Enum.find(fields, &(&1.field.name == :timestamp)).value == DateTime.from_unix!(631_065_600 + 227)
    end

    test "a timestamp declared as float32 leaves the compressed timestamp anchor as it is" do
      # the anchor starts at 0: a compressed timestamp with offset 3 is 3
      input =
        framed(
          <<0x40, 0, 0, 21::little-16, 1, 253, 4, 0x88>> <>
            <<0x00, 1000.0::little-float-32>> <>
            <<0x41, 0, 0, 20::little-16, 1, 3, 1, 0x02>> <>
            <<0xA3, 70>>
        )

      expected = DateTime.from_unix!(631_065_600 + 3)

      assert {:ok, records} = Decode.decode(input)
      assert %{fields: fields} = records |> Enum.filter(&match?(%FitData{}, &1)) |> List.last()
      assert Enum.find(fields, &(&1.field.name == :timestamp)).value == expected

      assert [%FitData{fields: fields}] = Enum.to_list(Decode.stream(input, only: [:record]))
      assert Enum.find(fields, &(&1.field.name == :timestamp)).value == expected
    end

    test "a date_time declared as several uint32 converts each element" do
      time_created = <<1::little-32, 0xFFFFFFFF::32, 2::little-32>>
      created = field(file_id(<<?a, 0, 0, 0>>, time_created), :time_created)

      assert created.value == [~U[1989-12-31 00:00:01Z], nil, ~U[1989-12-31 00:00:02Z]]
    end

    test "a date_time past the last DateTime keeps its raw value" do
      # time_created (field 4) declared as a uint64 (0x8F)
      definition = <<0x40, 0, 0, 0::16, 1, 4, 8, 0x8F>>
      created = field(framed(definition <> <<0x00, 2 ** 63::little-64>>), :time_created)

      assert created.value == 2 ** 63
    end

    test "a date_time declared as float32 keeps its float value" do
      # time_created (field 4) declared as a float32 (0x88)
      definition = <<0x40, 0, 0, 0::16, 1, 4, 4, 0x88>>
      created = field(framed(definition <> <<0x00, 1.5::little-float-32>>), :time_created)

      assert created.value == 1.5
    end

    test "an hr event_timestamp past the last DateTime stays unconverted" do
      # event_timestamp (field 9) declared as a uint64 (0x8F) seeds the accumulator of event_timestamp_12
      # (field 10, byte, size 3)
      definition = <<0x40, 0, 0, 132::little-16, 2, 9, 8, 0x8F, 10, 3, 0x0D>>
      data = <<255, 255, 255, 255, 255, 255, 255, 127, 0xFF, 0x0F, 0x00>>

      assert {:ok, records} = Decode.decode(framed(definition <> <<0x00>> <> data))

      # 2 ** 63 / 1024: the accumulated 12-bit values are lost to float precision, so all three are equal
      values = for %FitData{fields: fields} <- records, %{field: %{name: :event_timestamp}} = f <- fields, do: f.value
      assert values == [[9_007_199_254_740_992.0], 9_007_199_254_740_992.0, 9_007_199_254_740_992.0]
    end
  end

  # file_id (global message 0) with a string `product_name` (field 8) of 4 bytes and a `time_created`
  # (field 4, date_time) declared as `byte_size(time_created)` bytes of uint32.
  defp file_id(product_name, time_created) do
    definition = <<0x40, 0, 0, 0::16, 2, 8, 4, 0x07, 4, byte_size(time_created), 0x86>>
    framed(definition <> <<0x00>> <> product_name <> time_created)
  end

  defp framed(body) do
    input = <<12, 16, 0::16, byte_size(body)::little-32, ".FIT">> <> body
    input <> <<ExtFit.CRC.crc(input)::little-16>>
  end

  # The field `name` of the only data message `input` decodes to.
  defp field(input, name) do
    assert {:ok, records} = Decode.decode(input)
    assert [data] = Enum.filter(records, &match?(%FitData{}, &1))
    Enum.find(data.fields, &(&1.field.name == name))
  end

  defp flips(input) do
    size = byte_size(input)
    {_limit, variants, _boundaries} = tier(size)

    for i <- 1..variants do
      count = :rand.uniform(4)
      positions = for _ <- 1..count, do: :rand.uniform(size) - 1
      flipped = Enum.reduce(positions, input, &flip(&2, &1, :rand.uniform(255)))
      {"variant #{i} flipping #{inspect(positions)}", flipped}
    end
  end

  defp tier(size), do: Enum.find(@tiers, fn {limit, _, _} -> limit == :infinity or size <= limit end)

  defp flip(input, position, mask) do
    <<head::binary-size(^position), byte, tail::binary>> = input
    <<head::binary, Bitwise.bxor(byte, mask), tail::binary>>
  end

  defp truncations(input) do
    records =
      case Decode.decode(input) do
        {:ok, records} -> records
        {:error, _reason, records, _rest} -> records
      end

    offsets =
      records
      |> Enum.flat_map(fn record -> List.wrap(Map.get(record, :__chunk__)) end)
      |> Enum.map(& &1.offset)
      |> Enum.filter(&(&1 > 0 and &1 < byte_size(input)))
      |> Enum.uniq()

    offsets =
      case tier(byte_size(input)) do
        {_limit, _variants, :all} -> offsets
        {_limit, _variants, boundaries} -> Enum.take_every(offsets, max(div(length(offsets), boundaries), 1))
      end

    for offset <- offsets, do: {"truncated at record offset #{offset}", binary_part(input, 0, offset)}
  end

  # Returns the failures of one input: a raise from decode/2, or a raise other than DecodeError from stream/2.
  # decode/2 decodes every message. stream/2 runs without the CRC check, which a corrupted input fails before any
  # record, and with `only: [:record]`, so the other messages go through the skip path.
  defp check(fixture, label, input) do
    decode_failure =
      try do
        Decode.decode(input)
        []
      rescue
        error -> [failure(fixture, "#{label}, decode/2", error, __STACKTRACE__)]
      end

    stream_failure =
      try do
        Enum.to_list(Decode.stream(input, verify_crc: false, only: [:record]))
        []
      rescue
        DecodeError -> []
        error -> [failure(fixture, "#{label}, stream/2", error, __STACKTRACE__)]
      end

    decode_failure ++ stream_failure
  end

  defp failure(fixture, label, error, [top | _]) do
    {fixture, label, Exception.message(error), Exception.format_stacktrace_entry(top)}
  end
end
