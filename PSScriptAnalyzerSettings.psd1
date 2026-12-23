@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # Konsolenausgabe ist bei einem lokalen Server-Fenster gewollt
        'PSAvoidUsingWriteHost',
        # Interne Hilfsfunktionen, keine Cmdlets für Dritte
        'PSUseShouldProcessForStateChangingFunctions',
        'PSUseSingularNouns',
        # Bewusst leere catch-Blöcke (z. B. optionale Registry-Schlüssel)
        'PSAvoidUsingEmptyCatchBlock'
    )
}
