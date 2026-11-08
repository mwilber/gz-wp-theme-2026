<?php
/* greenzeta.com deployment probe - i50641 - read-only diagnostics */
header('Content-Type: text/plain; charset=utf-8');
echo "MARKER=i50641-deploy-probe\n";
echo "FILE=".__FILE__."\n";
echo "CWD=".@getcwd()."\n";
echo "id=".trim((string)@shell_exec('id 2>&1'))."\n";
echo "hostname=".trim((string)@shell_exec('hostname 2>&1'))."\n";
echo "uname=".trim((string)@shell_exec('uname -a 2>&1'))."\n";
echo "git=".trim((string)@shell_exec('cd '.escapeshellarg(dirname(__FILE__)).' && git log -1 --format="%H|%s" 2>&1'))."\n";
echo "wpconfig=".(@file_exists(dirname(__FILE__).'/../../../wp-config.php') ? 'present' : 'absent')."\n";
