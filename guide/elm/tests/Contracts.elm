module Contracts exposing (tests)

import Expect
import Json.Decode as Decode
import Protocol exposing (Reply(..), State(..))
import Test exposing (Test, describe, test)


tests : Test
tests =
    describe "Web converter"
        [ test "reject missing fields, wrong types and unknown events" <|
            \_ ->
                List.map (Decode.decodeString Protocol.reply >> Result.toMaybe)
                    [ "{}", "{\"id\":null}", "{\"id\":\"1\",\"kind\":\"done\"}", "{\"id\":1,\"kind\":\"done\"}", "{\"id\":1,\"kind\":\"unexpected\"}" ]
                    |> Expect.equal (List.repeat 5 Nothing)
        , test "decode a complete result" <|
            \_ ->
                Decode.decodeString Protocol.reply """{"kind":"done","id":8,"size":3,"text":"中","info":{"filename":"log"},"detail":"ok","code":0,"recovered":""}"""
                    |> Expect.equal (Ok (Done 8 (Protocol.Output "中" 3 [ ( "filename", "log" ) ] "" 0 "ok")))
        , test "ignore stale and canceled results" <|
            \_ ->
                let
                    finish : State -> State
                    finish =
                        Protocol.dispatch (Done 1 (Protocol.Output "AB" 2 [] "" 0 "ok"))
                in
                List.map finish [ Running 2 0, Canceled, Failed "bad", Idle ]
                    |> Expect.equal [ Running 2 0, Canceled, Failed "bad", Idle ]
        , test "error invalidates progress" <|
            \_ ->
                Running 9 0
                    |> Protocol.dispatch (Progress 9 50)
                    |> Protocol.dispatch (Error 9 "bad")
                    |> Protocol.dispatch (Progress 9 100)
                    |> Expect.equal (Failed "bad")
        , test "a failed strict conversion cannot download the previous bytes" <|
            \_ ->
                let
                    first : State
                    first =
                        Complete 1 (Protocol.Output "bad" 3 [] "" 0 "Recovered")

                    strict : State
                    strict =
                        Running 2 0 |> Protocol.dispatch (Error 2 "Invalid encoded input")
                in
                List.map Protocol.exportId [ first, Tuple.first (Protocol.changed first), Running 2 0, strict, Canceled ]
                    |> Expect.equal [ Just 1, Nothing, Nothing, Nothing, Nothing ]
        , test "editing cancels an active request" <|
            \_ -> Expect.equal Canceled (Tuple.first (Protocol.changed (Running 2 0)))
        , test "accept all printable ASCII, reject controls and non-ASCII" <|
            \_ ->
                List.map (Char.fromCode >> String.fromChar >> Protocol.validProfile) (List.range 31 127)
                    |> Expect.equal (False :: List.repeat 95 True ++ [ False ])
        ]
