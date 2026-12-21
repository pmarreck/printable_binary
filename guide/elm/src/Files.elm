module Files exposing (Format, Model, Msg, Panel, Side, Source, main)

import Browser
import Html exposing (Html, a, button, div, h2, input, label, option, p, progress, section, select, small, span, text, textarea)
import Html.Attributes as A
import Html.Events exposing (on, onCheck, onClick, onInput)
import Json.Decode as D
import Json.Encode as E
import Protocol as P exposing (FileRef, Reply(..), State(..))


type Side
    = Encode
    | Decode


type Source
    = Empty
    | Upload FileRef String
    | Pasted String


type Format
    = Bytewise
    | Textual
    | Payload
    | Container
    | Auto


type alias Panel =
    { source : Source, format : Format, preserve : String, toggle : Bool, state : State, note : String }


type alias Model =
    { encode : Panel, decode : Panel, side : Side, serial : Int, fault : String }


type Msg
    = FromHost D.Value
    | Choose Side FileRef
    | Edit String
    | Mode Side Format
    | Flag Side Bool
    | Keep Side String
    | Run
    | Clear Side
    | Cancel Side
    | Export String Int


panel : Side -> Panel
panel side =
    { source = Empty
    , format =
        if side == Encode then
            Bytewise

        else
            Auto
    , preserve = ""
    , toggle = False
    , state = Idle
    , note = ""
    }


route : String -> Side
route fragment =
    if fragment == "#decode" then
        Decode

    else
        Encode


init : D.Value -> ( Model, Cmd Msg )
init flags =
    case D.decodeValue D.string flags of
        Ok hash ->
            ( Model (panel Encode) (panel Decode) (route hash) 0 "", Cmd.none )

        Err err ->
            ( Model (panel Encode) (panel Decode) Encode 0 (D.errorToString err), Cmd.none )


name : Side -> String
name side =
    case side of
        Encode ->
            "encode"

        Decode ->
            "decode"


key : Side -> Format -> String
key side format =
    case format of
        Auto ->
            "auto"

        Bytewise ->
            if side == Encode then
                "text"

            else
                "bytewise"

        Textual ->
            "textual"

        Payload ->
            "payload"

        Container ->
            "container"


get : Side -> Model -> Panel
get side model =
    case side of
        Encode ->
            model.encode

        Decode ->
            model.decode


put : Side -> Panel -> Model -> Model
put side next model =
    case side of
        Encode ->
            { model | encode = next, fault = "" }

        Decode ->
            { model | decode = next, fault = "" }


start : Side -> Panel -> Model -> ( Model, Cmd Msg )
start side config model =
    let
        number : Int
        number =
            model.serial + 1

        stop : Cmd Msg
        stop =
            Tuple.second (P.changed config.state)

        finish : State -> Cmd Msg -> ( Model, Cmd Msg )
        finish state job =
            ( put side { config | state = state, note = "" } { model | serial = number }, Cmd.batch [ stop, job ] )

        run : ( String, E.Value ) -> ( Model, Cmd Msg )
        run source =
            finish (Running number 0)
                (P.request "file"
                    number
                    [ ( "side", E.string (name side) )
                    , ( "format", E.string (key side config.format) )
                    , ( "keep", E.string config.preserve )
                    , ( "toggle", E.bool config.toggle )
                    , source
                    ]
                )
    in
    if not (P.validProfile config.preserve) then
        finish (Failed "Use only printable ASCII for preserve.") Cmd.none

    else
        case config.source of
            Empty ->
                finish Idle Cmd.none

            Pasted "" ->
                finish Idle Cmd.none

            Pasted string ->
                run ( "text", E.string string )

            Upload file _ ->
                if file.size > 2147483648 then
                    finish (Failed "File exceeds the 2 GiB limit.") Cmd.none

                else
                    run ( "token", E.int file.token )


update : Msg -> Model -> ( Model, Cmd Msg )
update msg model =
    let
        change : Side -> (Panel -> Panel) -> ( Model, Cmd Msg )
        change side transform =
            start side (transform (get side model)) model
    in
    case msg of
        Choose side file ->
            change side (\c -> { c | source = Upload file "" })

        Mode side mode ->
            change side (\c -> { c | format = mode })

        Flag side flag ->
            change side (\c -> { c | toggle = flag })

        Keep side keep ->
            change side (\c -> { c | preserve = keep })

        Edit string ->
            let
                c : Panel
                c =
                    model.decode

                ( state, stop ) =
                    P.changed c.state
            in
            ( put Decode { c | source = Pasted string, state = state, note = "" } model, stop )

        Run ->
            start Decode model.decode model

        Export action number ->
            ( model, P.control action number )

        Cancel side ->
            let
                c : Panel
                c =
                    get side model

                ( state, stop ) =
                    P.changed c.state
            in
            ( put side { c | state = state } model, stop )

        Clear side ->
            let
                c : Panel
                c =
                    get side model
            in
            ( put side { c | source = Empty, state = Idle, note = "" } model, Cmd.batch [ Tuple.second (P.changed c.state), P.request "clear" 0 [ ( "side", E.string (name side) ) ] ] )

        FromHost value ->
            case D.decodeValue P.reply value of
                Ok (Route fragment) ->
                    ( { model | side = route fragment }, Cmd.none )

                Ok event ->
                    ( { model | encode = apply event model.encode, decode = apply event model.decode }, Cmd.none )

                Err error ->
                    ( { model | fault = D.errorToString error, encode = reset model.encode, decode = reset model.decode }, Cmd.batch [ Tuple.second (P.changed model.encode.state), Tuple.second (P.changed model.decode.state) ] )


reset : Panel -> Panel
reset c =
    { c | state = Idle, note = "" }


apply : Reply -> Panel -> Panel
apply event c =
    case ( event, c.state ) of
        ( Preview number string, Running active _ ) ->
            case c.source of
                Upload file _ ->
                    if number == active then
                        { c | source = Upload file string }

                    else
                        c

                _ ->
                    c

        ( Notice number message, Complete active _ ) ->
            if number == active then
                { c | note = message }

            else
                c

        _ ->
            { c | state = P.dispatch event c.state }


picker : Side -> Source -> Html Msg
picker side source =
    let
        decoder : D.Decoder FileRef
        decoder =
            D.map3 FileRef (D.field "name" D.string) (D.field "size" D.int) (D.field "token" D.int)
    in
    Html.node "pb-file"
        [ A.attribute "side" (name side)
        , on "picked" (D.map (Choose side) (D.field "detail" decoder))
        ]
        [ label [ A.id (name side ++ "Dropzone"), A.class "dropzone" ]
            [ text
                (case source of
                    Upload file _ ->
                        file.name ++ " · " ++ String.fromInt file.size ++ " bytes"

                    _ ->
                        "Drop a file or choose one"
                )
            , input
                [ A.type_ "file"
                , A.id
                    (if side == Encode then
                        "fileInput"

                     else
                        "decodeFileInput"
                    )
                ]
                []
            ]
        ]


caption : Format -> String
caption format =
    case format of
        Auto ->
            "Auto (tag, container or legacy bytewise)"

        Bytewise ->
            "Bytewise · .pbt"

        Textual ->
            "Tagged textual v1"

        Payload ->
            "Untagged textual v1"

        Container ->
            "File container · .pbf.json"


settings : Side -> Panel -> Html Msg
settings side config =
    let
        choices : List Format
        choices =
            [ Bytewise, Textual, Payload ]

        radio : Format -> Html Msg
        radio fmt =
            label [] [ input [ A.type_ "radio", A.name "encfmt", A.value (key side fmt), A.checked (config.format == fmt), onClick (Mode side fmt) ] [], text (caption fmt) ]
    in
    div [ A.class "settings" ]
        [ case side of
            Encode ->
                div [ A.class "formats" ] (List.map radio (choices ++ [ Container ]))

            Decode ->
                let
                    options : List Format
                    options =
                        Auto :: choices
                in
                label [] [ text "Input format", select [ A.id "decodeMode", onInput (\s -> Mode side (List.filter (\fmt -> key side fmt == s) options |> List.head |> Maybe.withDefault Auto)) ] (List.map (\fmt -> option [ A.value (key side fmt), A.selected (fmt == config.format) ] [ text (caption fmt) ]) options) ]
        , label []
            [ input
                [ A.id
                    (if side == Encode then
                        "rawInput"

                     else
                        "strictDecode"
                    )
                , A.type_ "checkbox"
                , A.checked config.toggle
                , onCheck (Flag side)
                ]
                []
            , text
                (if side == Encode then
                    "Allow literal leading tags in tagged textual input"

                 else
                    "Strict: reject invalid input instead of recovering"
                )
            ]
        , label [] [ text "Preserve printable ASCII (untagged only)", input [ A.id (name side ++ "Preserve"), A.value config.preserve, A.spellcheck False, A.autocomplete False, onInput (Keep side) ] [] ]
        ]


encodedText : Panel -> String
encodedText config =
    case config.source of
        Pasted string ->
            string

        Upload _ preview ->
            case config.state of
                Complete _ output ->
                    if String.isEmpty output.text then
                        preview

                    else
                        output.text

                _ ->
                    preview

        Empty ->
            ""


filePanel : Side -> Model -> Html Msg
filePanel side model =
    let
        c : Panel
        c =
            get side model

        isEncode : Bool
        isEncode =
            side == Encode

        prefix : String
        prefix =
            if isEncode then
                "enc"

            else
                "dec"

        save : String -> String -> Html Msg
        save action title =
            let
                attrs : List (Html.Attribute Msg)
                attrs =
                    case P.exportId c.state of
                        Just number ->
                            [ onClick (Export action number) ]

                        Nothing ->
                            [ A.disabled True ]
            in
            button (A.id (prefix ++ title ++ "Btn") :: attrs) [ text title ]
    in
    section [ A.id (name side ++ "Panel"), A.hidden (model.side /= side), A.class "file-grid" ]
        [ div [ A.class "inputs" ]
            [ h2 []
                [ text
                    (if isEncode then
                        "Choose source bytes"

                     else
                        "Restore a file"
                    )
                ]
            , picker side c.source
            , settings side c
            , small [] [ text "Files stay in this tab. Limit: 2 GiB, subject to browser memory. Containers retain metadata and verify CRC-32." ]
            , button [ A.id (prefix ++ "ClearBtn"), A.disabled (c.source == Empty), onClick (Clear side) ] [ text "Clear" ]
            ]
        , div [ A.class "result" ]
            [ label
                [ A.for
                    (if isEncode then
                        "encOutput"

                     else
                        "decodeInput"
                    )
                ]
                [ text
                    (if isEncode then
                        "Encoded output"

                     else
                        "Paste encoded text or drop a file"
                    )
                ]
            , textarea
                [ A.id
                    (if isEncode then
                        "encOutput"

                     else
                        "decodeInput"
                    )
                , A.readonly isEncode
                , A.value (encodedText c)
                , A.spellcheck False
                , A.rows 9
                , onInput Edit
                ]
                []
            , div [ A.class "samples" ]
                [ if isEncode then
                    save "copy" "Copy"

                  else
                    button [ A.id "decodeBtn", A.disabled (c.source == Empty || c.source == Pasted ""), onClick Run ] [ text "Decode" ]
                , save "download" "Download"
                ]
            , div [ A.attribute "role" "status", A.id (prefix ++ "Stats") ]
                [ case c.state of
                    Running _ percent ->
                        div [] [ progress [ A.max "100", A.value (String.fromInt percent) ] [], button [ onClick (Cancel side) ] [ text "Cancel" ] ]

                    Complete _ output ->
                        div [] [ p [] [ text output.detail ], div [ A.id (prefix ++ "Meta") ] (List.map (\( k, v ) -> p [] [ span [ A.class "kicker" ] [ text (k ++ " ") ], text v ]) output.info), text c.note ]

                    _ ->
                        text (P.errorMessage c.state)
                ]
            ]
        ]


view : Model -> Html Msg
view model =
    let
        tab : Side -> String -> Html Msg
        tab side title =
            a
                [ A.id ("tab" ++ title)
                , A.href ("#" ++ name side)
                , A.attribute "aria-current"
                    (if model.side == side then
                        "page"

                     else
                        "false"
                    )
                ]
                [ text title ]
    in
    div [ A.id "files" ]
        [ div [ A.class "samples tabs" ] [ tab Encode "Encode", tab Decode "Decode" ]
        , p [ A.attribute "role" "alert" ] [ text model.fault ]
        , filePanel Encode model
        , filePanel Decode model
        ]


main : Program D.Value Model Msg
main =
    Browser.element { init = init, view = view, update = update, subscriptions = always (P.receive FromHost) }
