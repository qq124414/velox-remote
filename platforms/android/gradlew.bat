@rem Gradle Wrapper script for Windows (pinned to Gradle 8.11.1).
@if "%DEBUG%"=="" @echo off
setlocal

set DIRNAME=%~dp0
if "%DIRNAME%"=="" set DIRNAME=.
set APP_HOME=%DIRNAME%
set WRAPPER_JAR=%APP_HOME%gradle\wrapper\gradle-wrapper.jar
set GRADLE_VERSION=8.11.1

if defined JAVA_HOME goto findJavaFromJavaHome
set JAVA_EXE=java.exe
%JAVA_EXE% -version >NUL 2>&1
if %ERRORLEVEL% equ 0 goto checkWrapper
echo ERROR: JAVA_HOME is not set and no 'java' command could be found in PATH. 1>&2
exit /b 1

:findJavaFromJavaHome
set JAVA_HOME=%JAVA_HOME:"=%
set JAVA_EXE=%JAVA_HOME%\bin\java.exe
if exist "%JAVA_EXE%" goto checkWrapper
echo ERROR: JAVA_HOME is set to an invalid directory: %JAVA_HOME% 1>&2
exit /b 1

:checkWrapper
if exist "%WRAPPER_JAR%" goto execute
where gradle >NUL 2>&1
if %ERRORLEVEL% neq 0 (
    echo ERROR: %WRAPPER_JAR% is missing and 'gradle' is not in PATH. 1>&2
    echo Run: gradle wrapper --gradle-version %GRADLE_VERSION% --distribution-type bin 1>&2
    exit /b 1
)
echo Bootstrapping Gradle %GRADLE_VERSION% wrapper JAR...
pushd "%APP_HOME%"
call gradle wrapper --gradle-version %GRADLE_VERSION% --distribution-type bin >NUL 2>&1
popd
if not exist "%WRAPPER_JAR%" (
    call gradle -p "%APP_HOME%" %*
    exit /b %ERRORLEVEL%
)

:execute
set DEFAULT_JVM_OPTS="-Xmx64m" "-Xms64m"
"%JAVA_EXE%" %DEFAULT_JVM_OPTS% %JAVA_OPTS% %GRADLE_OPTS% "-Dorg.gradle.appname=gradlew" -classpath "%WRAPPER_JAR%" org.gradle.wrapper.GradleWrapperMain %*
exit /b %ERRORLEVEL%
