rem defina a variavel com a localizacaodo repositorio oslib
@REM set REPOGIT_OSLIB=D:\repogit\oslib
set REPOGIT_OSLIB=c:\users\s906695097\repo\oslib

rem defina a variavel com a instalacao do terminal de desenvolvimento do mt5
@REM set TERMINAL=D:\programs\mt5\desen\MQL5
@REM set TERMINAL=D:\programs\mt5\desen\MQL5
set TERMINAL=c:\marco\app\mt5\MQL5

rem compilacao: execute este comando na pasta "include" do terminal onde ocorrerah a compilacao
mklink /D %TERMINAL%\Include\oslib %REPOGIT_OSLIB%

rem experts: execute este comando na pasta "Experts" do terminal onde ocorrerah a compilacao
mklink /D %TERMINAL%\Experts\oslib-ose %REPOGIT_OSLIB%\ose

rem indicadores: execute este comando na pasta "Indicators" do terminal onde ocorrerah a compilacao
mklink /D %TERMINAL%\Indicators\oslib-osi %REPOGIT_OSLIB%\osi

rem scripts: execute este comando na pasta "Scripts" do terminal onde ocorrerah a compilacao
mklink /D %TERMINAL%\Scripts\oslib-scr %REPOGIT_OSLIB%\scr
mklink /D %TERMINAL%\Scripts\oslib-tst %REPOGIT_OSLIB%\tst

rem scripts: execute este comando na pasta "Services" do terminal onde ocorrerah a compilacao
mklink /D %TERMINAL%\Services\oslib-svc %REPOGIT_OSLIB%\svc

rem templates: execute este comando na pasta "Templates" do terminal onde ocorrerah a compilacao
mklink /D %TERMINAL%\Profiles\Templates\oslib-ost %REPOGIT_OSLIB%\ost

rem orientacao para agentes de IA
mklink %TERMINAL%\AGENTS.md %REPOGIT_OSLIB%\AGENTS.md
