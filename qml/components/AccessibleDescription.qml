import QtQuick

// Keeps a text control's screen-reader description at `text`. Qt Quick's
// TextField and TextArea put their placeholder there themselves when
// accessibility comes on (at start-up with a screen reader running, or when
// one starts later) and when the placeholder changes. That bypasses a QML
// binding until one of its inputs changes, so a screen reader heard the
// example ("2008", "Eva Nováková") as if it were typed, and a password field
// lost the label leading its description. Whenever Qt changes it, it is put
// back.
QtObject {
    id: keeper

    property Item target: null
    property string text: ""

    function apply() {
        if (keeper.target && keeper.target.Accessible.description !== keeper.text)
            keeper.target.Accessible.description = keeper.text;
    }

    onTextChanged: apply()
    onTargetChanged: apply()
    Component.onCompleted: apply()

    property Connections _watch: Connections {
        target: keeper.target ? keeper.target.Accessible : null
        function onDescriptionChanged() { keeper.apply(); }
    }
}
