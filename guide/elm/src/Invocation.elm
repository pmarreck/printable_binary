module Invocation exposing (Invocation, Mode(..), build, command)

import Hex
import Json.Decode as D
import Protocol


type Mode
    = Bytewise
    | Tagged
    | Payload
    | Custom


type alias Invocation =
    { bytes : List Int, args : List String, decode : Maybe (List String) }


build : Mode -> String -> String -> String -> Result String Invocation
build mode source keep argv =
    Hex.parse source
        |> Result.andThen (arguments mode keep argv)


arguments : Mode -> String -> String -> List Int -> Result String Invocation
arguments mode keep argv bytes =
    let
        profile : String -> List String
        profile literal =
            if String.isEmpty literal then
                []

            else
                [ "-P", literal ]

        pair : List String -> Result String Invocation
        pair args =
            Ok (Invocation bytes args (Just ("-d" :: "--strict" :: args)))
    in
    if mode /= Custom && not (Protocol.validProfile keep) then
        Err "Use printable ASCII only."

    else
        case mode of
            Bytewise ->
                pair (profile keep)

            Tagged ->
                Ok (Invocation bytes [ "--textual" ] (Just [ "--decode-auto", "--strict" ]))

            Payload ->
                pair ([ "--textual", "--untagged" ] ++ profile keep)

            Custom ->
                if String.length argv > 2048 then
                    Err "Limit arguments to 2048 characters."

                else
                    case D.decodeString (D.list D.string) argv of
                        Ok args ->
                            if List.length args > 32 || List.any (String.contains "\u{0000}") args then
                                Err "Use at most 32 arguments without NUL."

                            else
                                Ok (Invocation bytes args Nothing)

                        Err _ ->
                            Err "Enter arguments as a JSON array of strings."


quote : String -> String
quote value =
    "'" ++ String.replace "'" "'\\''" value ++ "'"


command : Invocation -> String
command invocation =
    let
        cli : List String -> String
        cli args =
            " | printable-binary" ++ String.concat (List.map (\arg -> " " ++ quote arg) args)
    in
    "printf '%s' "
        ++ quote (Hex.format invocation.bytes)
        ++ " | xxd -r -p"
        ++ cli invocation.args
        ++ Maybe.withDefault "" (Maybe.map cli invocation.decode)
        ++ " | od -An -tx1"
