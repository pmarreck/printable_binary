module Hex exposing (format, parse, toHex)


digit : Int -> String
digit n =
    String.slice n (n + 1) "0123456789abcdef"


toHex : Int -> String
toHex n =
    digit (n // 16) ++ digit (modBy 16 n)


format : List Int -> String
format bytes =
    String.join " " (List.map toHex bytes)


nibble : Char -> Int
nibble c =
    if Char.isDigit c then
        Char.toCode c - 48

    else
        Char.toCode (Char.toLower c) - 87



-- @big_o {"function":"parse","id":"lab_hex","n":"hex characters","work":"characters visited","model":"O(n)"}


parse : String -> Result String (List Int)
parse text =
    if String.length text > 1024 then
        Err "Enter at most 256 bytes."

    else
        pairs (String.toList text) [] 0


pairs : List Char -> List Int -> Int -> Result String (List Int)
pairs chars bytes count =
    case chars of
        [] ->
            Ok (List.reverse bytes)

        c :: rest ->
            if List.member c [ ' ', '\t', '\n', '\u{000D}' ] then
                pairs rest bytes count

            else if count >= 256 then
                Err "Enter at most 256 bytes."

            else
                case rest of
                    low :: more ->
                        if Char.isHexDigit c && Char.isHexDigit low then
                            pairs more ((16 * nibble c + nibble low) :: bytes) (count + 1)

                        else
                            invalid

                    [] ->
                        invalid


invalid : Result String a
invalid =
    Err "Enter complete hex pairs, for example 41 00 ff."
