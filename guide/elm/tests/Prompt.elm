module Prompt exposing (tests)

import Expect
import Hex
import Invocation exposing (Mode(..))
import LineEditor
import Test exposing (Test, describe, test)


fresh : LineEditor.Editor
fresh =
    LineEditor.init { limit = 96, historyLimit = 16 }


edit : String -> LineEditor.Editor -> LineEditor.Editor
edit input editor =
    LineEditor.feed input editor |> Tuple.first


tests : Test
tests =
    describe "Hex prompt"
        [ test "insert at a split arrow and submit the entire command" <|
            \_ ->
                fresh
                    |> edit "82 2\u{001B}["
                    |> LineEditor.feed "D8\u{000D}"
                    |> Tuple.second
                    |> List.map (\source -> Invocation.build Bytewise source "" "")
                    |> Expect.equal [ Ok (Invocation.Invocation [ 130, 130 ] [] (Just [ "-d", "--strict" ])) ]
        , test "paste inserts text without submitting" <|
            \_ ->
                fresh
                    |> edit "82 2\u{001B}[D"
                    |> LineEditor.paste "8\n"
                    |> LineEditor.snapshot
                    |> Expect.equal { text = "82 82", cursor = 4 }
        , test "backspace before and delete at the cursor" <|
            \_ ->
                fresh
                    |> edit "a0fb\u{001B}[D\u{0008}\u{001B}[3~"
                    |> LineEditor.snapshot
                    |> Expect.equal { text = "a0", cursor = 2 }
        , test "history restores both draft and cursor" <|
            \_ ->
                fresh
                    |> edit "ab\u{000D}12\u{001B}[D\u{001B}[A\u{001B}[B"
                    |> LineEditor.snapshot
                    |> Expect.equal { text = "12", cursor = 1 }
        , test "wrap and resize count visible prompt cells" <|
            \_ ->
                let
                    editor : LineEditor.Editor
                    editor =
                        fresh |> edit "01 23 45 67 89 ab"
                in
                List.map (\columns -> LineEditor.position { columns = columns, prefix = 6 } editor) [ 23, 50 ]
                    |> Expect.equal [ { row = 1, column = 0 }, { row = 0, column = 23 } ]
        , test "malformed and oversized hex is not submitted" <|
            \_ ->
                List.map (Hex.parse >> Result.toMaybe) [ "a b", "gg", String.repeat 257 "00" ]
                    |> Expect.equal [ Nothing, Nothing, Nothing ]
        , test "reject non-string arguments" <|
            \_ -> Expect.err (Invocation.build Custom "ff" "" "[0]")
        ]
