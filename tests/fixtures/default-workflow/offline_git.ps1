# Keep the checkout's actual HTTPS origin visible to the publisher. Only Git
# commands that need transport get the test's URL rewrite to a local repository.
function git {
    if ($args -contains 'push' -or $args -contains 'ls-remote') {
        git.exe -c $env:MOCK_GIT_REDIRECT @args
    } else {
        git.exe @args
    }
}
