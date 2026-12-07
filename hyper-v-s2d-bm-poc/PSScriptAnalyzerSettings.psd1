@{
    Severity     = @('Error')
    ExcludeRules = @(
        # The lab password is a script parameter for a throwaway lab, and it must become a credential to reach the nodes.
        'PSAvoidUsingConvertToSecureStringWithPlainText'
    )
}
