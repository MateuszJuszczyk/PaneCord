// Shout: "!shout hello" is sent as "HELLO!".
// Hooks are plain functions on module.exports. They receive JSON values and return
// a string (the new content), an object ({ content, cancel, confirm }) or nothing.

var PREFIX = "!shout ";

function shout(content) {
    if (content.indexOf(PREFIX) !== 0) { return undefined; }
    var text = content.slice(PREFIX.length).trim();
    if (text.length === 0) { return { cancel: "Nothing to shout." }; }
    return text.toUpperCase() + PaneCord.settings.get("ending");
}

module.exports.onSend = function (message, context) {
    return shout(message.content);
};

module.exports.onEdit = function (message, context) {
    if (!PaneCord.settings.get("editsToo")) { return undefined; }
    return shout(message.content);
};

module.exports.onCommand = function (name, argumentsText, context) {
    if (argumentsText.length === 0) { return { cancel: "Usage: /shout your text" }; }
    return argumentsText.toUpperCase() + PaneCord.settings.get("ending");
};
