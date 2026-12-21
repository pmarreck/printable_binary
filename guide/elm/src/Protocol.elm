port module Protocol exposing (FileRef, Output, Reply(..), State(..), changed, control, dispatch, errorMessage, exportId, receive, reply, request, validProfile)

import Json.Decode as D exposing (Decoder)
import Json.Encode as E


port send : E.Value -> Cmd msg


port receive : (D.Value -> msg) -> Sub msg


type State
    = Idle
    | Running Int Int
    | Canceled
    | Failed String
    | Complete Int Output


type alias FileRef =
    { name : String, size : Int, token : Int }


type alias Output =
    { text : String
    , size : Int
    , info : List ( String, String )
    , recovered : String
    , code : Int
    , detail : String
    }


type Reply
    = Progress Int Int
    | Preview Int String
    | Done Int Output
    | Error Int String
    | Notice Int String
    | Route String
    | Key String
    | Paste String
    | Resize Int
    | TerminalError String


reply : Decoder Reply
reply =
    D.field "kind" D.string |> D.andThen decodeKind


decodeKind : String -> Decoder Reply
decodeKind kind =
    let
        number : Decoder Int
        number =
            D.field "id" D.int

        message : Decoder String
        message =
            D.field "text" D.string
    in
    case kind of
        "progress" ->
            D.map2 Progress number (D.field "percent" D.int)

        "preview" ->
            D.map2 Preview number message

        "error" ->
            D.map2 Error number message

        "notice" ->
            D.map2 Notice number message

        "route" ->
            D.map Route message

        "key" ->
            D.map Key message

        "paste" ->
            D.map Paste message

        "resize" ->
            D.map Resize (D.field "columns" D.int)

        "terminalError" ->
            D.map TerminalError message

        "done" ->
            D.map2 Done
                number
                (D.map6 Output
                    message
                    (D.field "size" D.int)
                    (D.field "info" (D.keyValuePairs D.string))
                    (D.field "recovered" D.string)
                    (D.field "code" D.int)
                    (D.field "detail" D.string)
                )

        _ ->
            D.fail ("Unknown reply: " ++ kind)


request : String -> Int -> List ( String, E.Value ) -> Cmd msg
request kind number fields =
    send (E.object (( "kind", E.string kind ) :: ( "id", E.int number ) :: fields))


control : String -> Int -> Cmd msg
control kind number =
    request kind number []


current : Int -> State -> Bool
current number state =
    case state of
        Running active _ ->
            active == number

        _ ->
            False


changed : State -> ( State, Cmd msg )
changed state =
    case state of
        Running number _ ->
            ( Canceled, control "cancel" number )

        Complete number _ ->
            ( Idle, control "discard" number )

        _ ->
            ( Idle, Cmd.none )


dispatch : Reply -> State -> State
dispatch event state =
    let
        apply : Int -> State -> State
        apply number next =
            if current number state then
                next

            else
                state
    in
    case event of
        Progress number percent ->
            apply number (Running number percent)

        Done number output ->
            apply number (Complete number output)

        Error number message ->
            apply number (Failed message)

        _ ->
            state


exportId : State -> Maybe Int
exportId state =
    case state of
        Complete number _ ->
            Just number

        _ ->
            Nothing


validProfile : String -> Bool
validProfile =
    String.all (\char -> char >= ' ' && char <= '~')


errorMessage : State -> String
errorMessage state =
    case state of
        Failed reason ->
            reason

        Canceled ->
            "Canceled"

        _ ->
            ""
