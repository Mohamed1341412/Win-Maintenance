@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        'PSAvoidUsingWriteHost',                      # console UI output is intentional
        'PSUseShouldProcessForStateChangingFunctions', # maintenance tasks, not cmdlets
        'PSAvoidUsingEmptyCatchBlock',                # deliberate best-effort cleanup/probes
        'PSUseSingularNouns',                         # private helpers only
        'PSReviewUnusedParameter',                    # params used in nested scriptblocks
        'PSUseUsingScopeModifierInNewRunspaces',      # -ArgumentList, not $using:
        'PSUseDeclaredVarsMoreThanAssignments'        # Pester BeforeAll scoping
    )
}
