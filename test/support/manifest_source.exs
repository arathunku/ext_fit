defmodule ExtFit.ManifestSource do
  @moduledoc false

  @doc """
  An integer as the project formatter (Styler) writes it: five digits or more get underscores, so a
  generated manifest passes `mix format --check-formatted`.
  """
  def integer(number) when is_integer(number) and number >= 10_000 do
    number |> Integer.to_string() |> String.reverse() |> String.replace(~r/\d{3}(?=\d)/, "\\0_") |> String.reverse()
  end

  def integer(number) when is_integer(number), do: Integer.to_string(number)
end
