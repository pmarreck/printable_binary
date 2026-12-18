defmodule PrintableBinary.Textual do
  @moduledoc false
  @marker "\uF000"
  @text @marker <> "ρΤ"
  @byte @marker <> "ρΒ"
  @text_end @marker <> "/ρΤ"
  @byte_end @marker <> "/ρΒ"

  # Frozen Unicode 16.0 Cc/Cf/White_Space minus SPACE, ZWNJ and ZWJ.
  defguardp sensitive(cp) when cp in 0x7F..0xA0 or cp in 0x600..0x605 or
    cp in 0x890..0x891 or cp in 0x2000..0x200B or cp in 0x200E..0x200F or
    cp in 0x2028..0x202F or cp in 0x205F..0x2064 or cp in 0x2066..0x206F or
    cp in 0xFFF9..0xFFFB or cp in 0x13430..0x1343F or cp in 0x1BCA0..0x1BCA3 or
    cp in 0x1D173..0x1D17A or cp in 0xE0020..0xE007F or
    cp in [0xAD, 0x61C, 0x6DD, 0x70F, 0x8E2, 0x1680, 0x180E, 0x3000, 0xFEFF,
           0x110BD, 0x110CD, 0xE0001]

  def encode(source, untagged, maps) do
    prefix = if untagged, do: "", else: @text <> "1_"
    emit(source, prefix, maps)
  end

  defp emit(<<>>, output, _maps), do: output
  defp emit(<<cp::utf8, rest::binary>>, output, maps) do
    piece = encoded(cp, maps)
    emit(rest, <<output::binary, piece::binary>>, maps)
  end
  defp emit(<<byte, rest::binary>>, output, {glyphs, _} = maps) do
    emit(rest, <<output::binary, elem(glyphs, byte)::binary>>, maps)
  end

  defp encoded(32, _), do: " "
  defp encoded(cp, {glyphs, _}) when cp < 128, do: elem(glyphs, cp)
  defp encoded(cp, {glyphs, _}) when sensitive(cp) do
    bytes = <<cp::utf8>>
    for <<byte <- bytes>>, into: "", do: elem(glyphs, byte)
  end
  defp encoded(cp, {_, inverse}) do
    glyph = <<cp::utf8>>
    if glyph == @marker or Map.has_key?(inverse, glyph), do: @marker <> glyph, else: glyph
  end

  def frame(input, :bytewise, false), do: {:ok, input, :bytewise, 0}
  def frame(input, :textual, true), do: {:ok, input, :textual, 0}
  def frame(@text <> suffix, mode, false), do: parse(suffix, mode, :textual, @text_end, @byte_end)
  def frame(@byte <> suffix, mode, false), do: parse(suffix, mode, :bytewise, @byte_end, @text_end)
  def frame(input, :auto, false), do: {:ok, input, :bytewise, 0}
  def frame(_, :textual, false), do: {:error, :missing_tag}

  defp parse(suffix, mode, kind, closing, other) do
    with {:ok, body, offset} <- version(suffix) do
      cond do
        mode == :textual and kind == :bytewise -> {:error, :mismatched_tag}
        String.ends_with?(body, other) -> {:error, :mismatched_tag}
        String.ends_with?(body, closing) ->
          {:ok, binary_part(body, 0, byte_size(body) - byte_size(closing)), kind, offset}
        true -> {:ok, body, kind, offset}
      end
    end
  end

  defp version("_" <> body), do: {:ok, body, 8}
  defp version("1_" <> body), do: {:ok, body, 9}
  defp version(<<"1", digit, _::binary>>) when digit in ?0..?9, do: {:error, :unsupported_version}
  defp version("1" <> _), do: {:error, :malformed_tag}
  defp version(<<digit, _::binary>>) when digit in ?0..?9, do: {:error, :unsupported_version}
  defp version(_), do: {:error, :malformed_tag}

  # Combine at most four decoded single-byte tokens. A complete UTF-8 unit
  # can have a redundant wire spelling even when each token alone is valid.
  def unit(input, {_, inverse} = maps) do
    first = token(input, inverse)
    {decoded, rest} =
      case first do
        {<<byte>>, tail} when byte in 0xC2..0xF4 ->
          width = cond do
            byte < 0xE0 -> 2
            byte < 0xF0 -> 3
            true -> 4
          end
          combine(<<byte>>, tail, width, first, inverse)
        _ -> first
      end
    used = byte_size(input) - byte_size(rest)
    valid = encode(decoded, true, maps) == binary_part(input, 0, used)
    {valid, decoded, used, rest}
  end

  defp combine(bytes, tail, width, first, inverse) do
    cond do
      byte_size(bytes) == width ->
        case bytes do
          <<_::utf8>> -> {bytes, tail}
          _ -> first
        end
      tail == "" -> first
      true ->
        case token(tail, inverse) do
          {<<b>>, rest} when b in 128..191 -> combine(<<bytes::binary, b>>, rest, width, first, inverse)
          _ -> first
        end
    end
  end

  defp token(<<@marker, cp::utf8, rest::binary>> = input, inverse) do
    glyph = <<cp::utf8>>
    if glyph == @marker or (cp > 127 and Map.has_key?(inverse, glyph)),
      do: {glyph, rest},
      else: {@marker, binary_part(input, 3, byte_size(input) - 3)}
  end
  defp token(<<cp::utf8, rest::binary>>, inverse) do
    glyph = <<cp::utf8>>
    case Map.fetch(inverse, glyph) do
      {:ok, byte} -> {<<byte>>, rest}
      :error -> {glyph, rest}
    end
  end
  defp token(<<byte, rest::binary>>, _), do: {<<byte>>, rest}
end
