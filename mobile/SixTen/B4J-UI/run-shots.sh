#!/bin/sh
# Renders every tab at phone sizes into shots/ (JavaFX from the JDK B4J uses; same JVM flags as B4J release builds).
J=/c/Java/jdk-19.0.2
B4J="/c/Program Files/Anywhere Software/B4J"
cd "$(dirname "$0")" && "$J/bin/java" --module-path "$J/javafx/lib" $(cat "$B4J/release_java_modules.txt") -jar Objects/SixTenUI.jar "$@"
