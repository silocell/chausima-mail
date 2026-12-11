/* Spire OS installer slideshow */
import QtQuick 2.0;
import calamares.slideshow 1.0;
Presentation {
    id: presentation
    function nextSlide() { presentation.goToNextSlide(); }
    Timer { interval: 6000; running: presentation.activatedInCalamares; repeat: true; onTriggered: nextSlide() }
    Slide { Rectangle { anchors.fill: parent; color: "#1c2a6b"
        Text { anchors.centerIn: parent; color: "white"; font.pixelSize: 26; horizontalAlignment: Text.AlignHCenter
               text: "Welcome to Spire OS\nLinux with a Windows-style desktop" } } }
    Slide { Rectangle { anchors.fill: parent; color: "#1c2a6b"
        Text { anchors.centerIn: parent; color: "white"; font.pixelSize: 22; horizontalAlignment: Text.AlignHCenter
               text: "Windows programs (.exe) open with Wine.\nSteam runs Windows games with Proton." } } }
    Slide { Rectangle { anchors.fill: parent; color: "#1c2a6b"
        Text { anchors.centerIn: parent; color: "white"; font.pixelSize: 22; horizontalAlignment: Text.AlignHCenter
               text: "Android apps run with Waydroid.\nThousands more apps in Software (Flathub)." } } }
    Slide { Rectangle { anchors.fill: parent; color: "#1c2a6b"
        Text { anchors.centerIn: parent; color: "white"; font.pixelSize: 22; horizontalAlignment: Text.AlignHCenter
               text: "It's your computer: no ads, no tracking.\nTinker with anything." } } }
    function onActivate() { presentation.currentSlide = 0; }
    function onLeave() { }
}
