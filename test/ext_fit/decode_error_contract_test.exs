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

  defp framed(body), do: <<12, 16, 0::16, byte_size(body)::little-32, ".FIT">> <> body

  defp assert_contract(input, records, rest) do
    encoded = Encode.encode!(records) <> rest

    case ByteDiff.first_difference(input, encoded, records) do
      nil -> :ok
      difference -> flunk("encode!(records) <> rest differs from the input\n" <> difference)
    end
  end
end
