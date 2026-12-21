module Lab exposing (Model, Msg, main)

import Array exposing (Array)
import Browser
import Hex
import Html exposing (Html, button, div, form, h2, input, label, option, p, pre, select, small, span, text, textarea)
import Html.Attributes as A
import Html.Events exposing (onClick, onInput, onSubmit)
import Invocation exposing (Invocation, Mode(..))
import Json.Decode as D
import Json.Encode as E
import LineEditor
import Protocol as P exposing (Reply(..), State(..))


type alias Model =
    { source : String
    , mode : Mode
    , keep : String
    , argv : String
    , glyphs : Array String
    , serial : Int
    , state : State
    , editor : LineEditor.Editor
    , columns : Int
    , terminalError : String
    }


type Msg
    = FromHost D.Value
    | Run
    | Cancel
    | Edit String
    | Profile String
    | Args String
    | Sample String Mode String
    | Select String
    | Help
    | Reset


fixture : String
fixture =
    "48 69 00 22 5c ff 0a"


initial : Model
initial =
    { source = fixture
    , mode = Bytewise
    , keep = ""
    , argv = "[\"--textual\"]"
    , glyphs = Array.empty
    , serial = 0
    , state = Idle
    , editor = LineEditor.init { limit = 96, historyLimit = 16 }
    , columns = 40
    , terminalError = ""
    }


init : D.Value -> ( Model, Cmd Msg )
init flags =
    case D.decodeValue (D.array D.string) flags of
        Ok table ->
            if Array.length table == 256 then
                run { initial | glyphs = table }

            else
                ( { initial | state = Failed "Incomplete byte map." }, Cmd.none )

        Err error ->
            ( { initial | state = Failed (D.errorToString error) }, Cmd.none )


invocation : Model -> Result String Invocation
invocation model =
    Invocation.build model.mode model.source model.keep model.argv


change : State -> Model -> ( Model, Cmd Msg )
change state model =
    ( { model | state = state }, Tuple.second (P.changed model.state) )


run : Model -> ( Model, Cmd Msg )
run model =
    case invocation model of
        Err message ->
            change (Failed message) model

        Ok job ->
            let
                number : Int
                number =
                    model.serial + 1

                request : Cmd Msg
                request =
                    P.request "lab"
                        number
                        [ ( "bytes", E.list E.int job.bytes )
                        , ( "args", E.list E.string job.args )
                        , ( "decode", Maybe.withDefault E.null (Maybe.map (E.list E.string) job.decode) )
                        ]
            in
            ( { model | serial = number, state = Running number 0 }, Cmd.batch [ Tuple.second (P.changed model.state), request ] )


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    case msg of
        Run ->
            run model

        Cancel ->
            change Canceled model

        Edit source ->
            change Idle { model | source = source }

        Profile keep ->
            change Idle { model | keep = keep }

        Args argv ->
            change Idle { model | argv = argv }

        Sample source mode keep ->
            run { model | source = source, mode = mode, keep = keep }

        Reset ->
            run { initial | serial = model.serial, state = model.state, glyphs = model.glyphs, columns = model.columns, terminalError = model.terminalError }

        Help ->
            run { model | mode = Custom, argv = "[\"--help\"]" }

        Select value ->
            case value of
                "tag" ->
                    run { model | mode = Tagged, keep = "" }

                "text" ->
                    run { model | mode = Payload }

                "command" ->
                    run { model | mode = Custom, keep = "" }

                _ ->
                    run { model | mode = Bytewise }

        FromHost value ->
            case D.decodeValue P.reply value of
                Err error ->
                    change (Failed (D.errorToString error)) model

                Ok event ->
                    receive event model


receive : Reply -> Model -> ( Model, Cmd Msg )
receive event model =
    case event of
        Resize columns ->
            ( { model | columns = max 1 columns }, Cmd.none )

        TerminalError error ->
            ( { model | terminalError = error }, Cmd.none )

        Paste chunk ->
            ( { model | editor = LineEditor.paste chunk model.editor }, Cmd.none )

        Key chunk ->
            let
                ( editor, lines ) =
                    LineEditor.feed chunk model.editor
            in
            case lines of
                [] ->
                    ( { model | editor = editor }, Cmd.none )

                [ line ] ->
                    run { model | source = line, editor = editor }

                _ ->
                    change (Failed "Submit one line at a time.") { model | editor = editor }

        _ ->
            ( { model | state = P.dispatch event model.state }, Cmd.none )


status : State -> String
status state =
    case state of
        Idle ->
            "Ready to run"

        Running _ _ ->
            "Running…"

        Failed _ ->
            "Stopped"

        Canceled ->
            "Canceled"

        Complete _ output ->
            output.detail


frame : Model -> E.Value
frame model =
    let
        point : { row : Int, column : Int }
        point =
            LineEditor.position { columns = model.columns, prefix = 6 } model.editor
    in
    E.object
        [ ( "line", E.string (LineEditor.snapshot model.editor).text )
        , ( "cursor", E.int (LineEditor.snapshot model.editor).cursor )
        , ( "row", E.int point.row )
        , ( "column", E.int point.column )
        , ( "source", E.string (Hex.parse model.source |> Result.map Hex.format |> Result.withDefault "check hex") )
        , ( "status", E.string (status model.state) )
        , ( "preview"
          , E.string
                (case model.state of
                    Complete _ output ->
                        String.left 48 output.text

                    _ ->
                        ""
                )
          )
        ]


terminal : Model -> Html Msg
terminal model =
    div [ A.class "shell", A.id "shell" ]
        [ div [ A.class "line" ] [ text "Ghostty / hex prompt", span [] [ text "Local WASM" ] ]
        , p [] [ text "Type hex pairs, then Enter. Try 41 00 ff. Use ↑ and ↓ for history. Limit: 96 characters. This is not a shell." ]
        , if String.isEmpty model.terminalError then
            Html.node "pb-prompt" [ A.id "tty", A.attribute "aria-label" "Hex prompt", A.attribute "data-frame" (E.encode 0 (frame model)) ] []

          else
            p [ A.attribute "role" "alert" ] [ text model.terminalError ]
        ]


kind : Int -> String
kind n =
    if n < 32 || n == 127 then
        "control"

    else if n > 127 then
        "high"

    else
        "ascii"


caption : Int -> String
caption n =
    case n of
        0 ->
            "NUL"

        10 ->
            "LF"

        13 ->
            "CR"

        9 ->
            "TAB"

        32 ->
            "space"

        34 ->
            "quote"

        92 ->
            "backslash"

        127 ->
            "DEL"

        _ ->
            kind n


cell : Model -> Int -> Html Msg
cell model byte =
    let
        ascii : String
        ascii =
            String.fromChar (Char.fromCode byte)

        glyph : String
        glyph =
            if String.contains ascii model.keep then
                ascii

            else
                Array.get byte model.glyphs |> Maybe.withDefault "?"
    in
    div [ A.class "cell", A.attribute "data-kind" (kind byte) ]
        [ span [] [ text (Hex.toHex byte) ], Html.strong [] [ text glyph ], Html.i [] [ text (caption byte) ] ]


action : String -> Msg -> String -> Html Msg
action id msg title =
    button [ A.id id, A.type_ "button", onClick msg ] [ text title ]


inputs : Model -> Html Msg
inputs model =
    let
        choice : Mode -> String -> String -> Html Msg
        choice mode key title =
            option [ A.value key, A.selected (model.mode == mode) ] [ text title ]

        field : String -> String -> (String -> Msg) -> Html Msg
        field id value edit =
            input [ A.id id, A.value value, A.spellcheck False, onInput edit, A.disabled (id == "keep" && model.mode == Tagged) ] []
    in
    div [ A.class "inputs" ]
        [ div [ A.class "line" ] [ label [ A.for "hex" ] [ text "Input / hex" ], action "reset" Reset "Reset" ]
        , textarea [ A.id "hex", A.value model.source, A.spellcheck False, A.rows 2, A.attribute "aria-describedby" "limit", onInput Edit ] []
        , small [ A.id "limit" ] [ text "Enter pairs of hex digits, up to 256 bytes." ]
        , div [ A.class "samples" ]
            [ action "binary" (Sample fixture Bytewise "") "Mixed bytes"
            , action "cjk" (Sample "e4 b8 ad e6 96 87 20 e6 97 a5 e6 9c ac e8 aa 9e 20 ed 95 9c ea b8 80 0a" Tagged "") "CJK log"
            , action "url" (Sample "43 3a 5c 6c 6f 67 20 68 74 74 70 73 3a 2f 2f 70 62 2e 74 65 73 74 2f" Payload ":/\\") "Path + URL"
            , action "help" Help "CLI help"
            ]
        , div [ A.class "choices" ]
            [ label []
                [ text "Mode"
                , select [ A.id "mode", onInput Select ]
                    [ choice Bytewise "bytes" "Bytewise"
                    , choice Tagged "tag" "Textual · tagged"
                    , choice Payload "text" "Textual · untagged"
                    , choice Custom "command" "Single CLI command"
                    ]
                ]
            , if model.mode == Custom then
                text ""

              else
                label [] [ text "Preserve -P", field "keep" model.keep Profile ]
            ]
        , if model.mode == Custom then
            label []
                [ text "Arguments / JSON array"
                , field "argv" model.argv Args
                , small [] [ text "Standard streams only. No files or shell. 32 KiB stdout, 8 KiB stderr, 10 seconds." ]
                ]

          else
            text ""
        , button [ A.id "run", A.type_ "submit" ]
            [ text
                (if model.mode == Custom then
                    "Run CLI →"

                 else
                    "Run round trip →"
                )
            ]
        , case model.state of
            Running _ _ ->
                action "cancel" Cancel "Cancel"

            _ ->
                text ""
        ]


results : Model -> Html Msg
results model =
    let
        output : P.Output
        output =
            case model.state of
                Complete _ value ->
                    value

                _ ->
                    P.Output "" 0 [] "" 0 ""

        size : String
        size =
            case model.state of
                Complete _ _ ->
                    String.fromInt output.size ++ " bytes · exit " ++ String.fromInt output.code

                _ ->
                    ""

        custom : Bool
        custom =
            model.mode == Custom
    in
    div [ A.class "result" ]
        [ div [ A.class "line" ]
            [ label [ A.for "wire" ]
                [ text
                    (if custom then
                        "stdout / UTF-8 preview"

                     else
                        "Printable UTF-8"
                    )
                ]
            , span [ A.id "size" ] [ text size ]
            ]
        , textarea
            [ A.id "wire"
            , A.rows
                (if custom then
                    6

                 else
                    2
                )
            , A.readonly True
            , A.value output.text
            ]
            []
        , small []
            [ text
                (if custom || output.code /= 0 then
                    "Output / hex"

                 else
                    "Strict decode / recovered hex"
                )
            ]
        , pre [ A.id "decoded" ]
            [ text
                (if not (String.isEmpty size) && String.isEmpty output.recovered then
                    "(empty)"

                 else
                    output.recovered
                )
            ]
        , small [] [ text "Repeat in Bash · stdout only" ]
        , pre [ A.id "commands" ] [ text (invocation model |> Result.map Invocation.command |> Result.withDefault "") ]
        , pre [ A.id "diagnostics" ] [ text (output.info |> List.filter (\( _, v ) -> not (String.isEmpty v)) |> List.map (\( k, v ) -> k ++ ": " ++ v) |> String.join "\n") ]
        ]


view : Model -> Html Msg
view model =
    div [ A.id "live" ]
        [ div [ A.class "line" ] [ h2 [ A.id "lab-title" ] [ text "Byte lab" ], span [ A.id "status", A.attribute "role" "status" ] [ text (status model.state) ] ]
        , small [] [ text "Bytewise key · source hex / glyph / type" ]
        , div [ A.id "cells", A.class "strip", A.attribute "aria-label" "Source hex and corresponding bytewise glyphs" ]
            (invocation model |> Result.map (\job -> List.map (cell model) job.bytes) |> Result.withDefault [])
        , form [ A.id "editor", A.autocomplete False, onSubmit Run ] [ inputs model, results model ]
        , p [ A.id "feedback", A.attribute "role" "alert" ] [ text (P.errorMessage model.state) ]
        , terminal model
        ]


main : Program D.Value Model Msg
main =
    Browser.element { init = init, update = update, view = view, subscriptions = always (P.receive FromHost) }
