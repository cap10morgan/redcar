#!/usr/bin/perl
# A stand-in for `claude -p` that speaks the same stream-json, for tests. What it does is decided
# by the first word of each message. Everything it is given goes to $FAKE_LOG.
use strict; use warnings; use JSON::PP; use Time::HiRes qw(sleep);
$| = 1;
my $json = JSON::PP->new->canonical->allow_nonref->utf8;
open(my $log, '>>', $ENV{FAKE_LOG}) or die; { my $old = select($log); $| = 1; select($old); }
print $log $json->encode({ args => [@ARGV], pid => $$, states => $ENV{CLAUDE_CODE_EMIT_SESSION_STATE_EVENTS} }), "\n";

my %arg; for my $i (0 .. $#ARGV) { $arg{$ARGV[$i]} = $ARGV[$i + 1] if $ARGV[$i] =~ /^--/ }
my $session = $arg{'--resume'} // $arg{'--session-id'};
my $mode = ($arg{'--permission-mode'} // 'default') eq 'manual' ? 'default' : $arg{'--permission-mode'};
my ($n, $cost, $busy, $deaf, $lingers, $behind, @queue, @replay, %pending) = (0, 0, 0, 0, 0);
$SIG{TERM} = sub { exit 143 unless $deaf };

sub out { print $json->encode($_[0]), "\n" }
sub sys { out({ type => 'system', subtype => shift, @_ }) }
sub text { my $t = shift; $n++; my $id = "msg_$$" . "_$n";
    out({ type => 'stream_event', event => { type => 'content_block_start', index => 0, content_block => { type => 'text', text => '' } }, api_message_id => $id, parent_tool_use_id => undef });
    out({ type => 'stream_event', event => { type => 'content_block_delta', index => 0, delta => { type => 'text_delta', text => $_ } }, api_message_id => $id, parent_tool_use_id => undef }) for $t =~ /(.{1,8})/sg;
    out({ type => 'assistant', parent_tool_use_id => undef, message => { id => $id, model => 'claude-fake', role => 'assistant', content => [{ type => 'text', text => $t }], usage => { input_tokens => 100, cache_read_input_tokens => 400, output_tokens => 0 } } });
    return $t }
sub tool { my ($name, $input) = @_; $n++; my $id = "toolu_$$" . "_$n";
    out({ type => 'assistant', parent_tool_use_id => undef, message => { id => "msg_$id", model => 'claude-fake', role => 'assistant', content => [{ type => 'tool_use', id => $id, name => $name, input => $input }] } });
    return $id }
sub tool_done { my ($id, $text, $error) = @_;
    out({ type => 'user', parent_tool_use_id => undef, message => { role => 'user', content => [{ type => 'tool_result', tool_use_id => $id, content => $text, is_error => $error ? JSON::PP::true : JSON::PP::false }] } }) }
sub request { my ($tool, $input, @suggestions) = @_; my $id = tool($tool, $input); my $r = "req_$id";
    sys('session_state_changed', state => 'requires_action');
    $pending{$r} = { tool => $tool, id => $id };
    out({ type => 'control_request', request_id => $r, request => { subtype => 'can_use_tool', tool_name => $tool, input => $input, tool_use_id => $id, permission_suggestions => [@suggestions] } }) }
sub result { my ($t, %more) = @_; $cost += 0.01; $busy = 0;
    out({ type => 'result', subtype => 'success', is_error => JSON::PP::false, terminal_reason => 'completed', result => $t, total_cost_usd => $cost, session_id => $session,
        model_usage_since_last_result => { 'claude-fake' => { costUSD => 0.01 } }, modelUsage => { 'claude-fake' => { contextWindow => 1000 } }, %more });
    delete $more{x}; next_message() }
sub next_message {
    if (my $m = shift @queue) { return begin($m) }
    sys('session_state_changed', state => 'idle') }
sub lifecycle { my ($m, $s) = @_; out({ type => 'command_lifecycle', command_uuid => $m->{uuid}, state => $s }) if $m->{uuid} }

sub begin { my $m = shift; $busy = 1;
    sys('session_state_changed', state => 'running');
    lifecycle($m, 'started');
    sys('hook_started', hook_name => 'SessionStart:startup');
    sys('init', session_id => $session, permissionMode => $mode, model => 'claude-fake');
    my $c = $m->{message}{content}; $c = join(' ', map { $_->{text} // '[image]' } @$c) if ref $c;
    # What Redcar says first when it sends an agent back to its pull request.
    $c =~ s/^This is about a pull request you made\..*?\n\n//s;
    # And when it asks again what was put aside.
    $c =~ s/^You asked me earlier: .*?\n\nMy answer: //s;
    act($c) }

# Prints a captured session, stopping wherever the real one waited for an answer.
sub replay {
    while (defined(my $line = shift @replay)) {
        my $m = $json->decode($line);
        next if $m->{type} eq 'control_response' || $m->{type} eq 'command_lifecycle';
        print $line;
        if ($m->{type} eq 'control_request') { $pending{$m->{request_id}} = { replay => 1 }; return } }
    $busy = 0; next_message() }

sub act { my $c = shift;
    if ($c =~ /^say (.*)/s) { result(text($1)) }
    elsif ($c =~ /^askmany/) { request('AskUserQuestion', { questions => [map { { question => $_, header => 'H', multiSelect => JSON::PP::false, options => [{ label => 'Yes', description => '' }, { label => 'No', description => '' }] } } 'First?', 'Second?'] }) }
    elsif ($c =~ /^ask ?(.*)/s) { request('AskUserQuestion', { questions => [{ question => $1 || 'Which color?', header => 'Color', multiSelect => JSON::PP::false, options => [{ label => 'Red', description => 'warm' }, { label => 'Blue', description => 'cool' }] }] }) }
    # Asks again after a restart, as Claude does: for the same with "again", for something else with "other".
    elsif ($c =~ /^You asked to use Bash:\n\n(again|other)\b/) { act('permit ' . ($1 eq 'again' ? 'again' : 'rm -rf everything')) }
    elsif ($c =~ /^permit (.*)/s) { my $p = $1; request('Bash', { command => $p, description => 'Create a folder' },
        { type => 'addRules', behavior => 'allow', destination => 'localSettings', rules => [{ toolName => 'Bash', ruleContent => "$p *" }] },
        { type => 'addDirectories', directories => ['/'], destination => 'session' }, { type => 'setMode', mode => 'acceptEdits', destination => 'session' }) }
    # Makes a pull request the way Claude does, with an address of the test's choice.
    elsif ($c =~ /^opens (\S+)/) { tool_done(tool('Bash', { command => "git push -u origin mine && gh pr create --draft --title 'Fix'", description => 'Open a pull request' }), "Creating draft pull request for mine into main\n\n$1\n"); result(text('Opened it')) }
    elsif ($c =~ /^write/) { request('Write', { file_path => '/tmp/a.txt', content => 'hi' }, { type => 'setMode', mode => 'acceptEdits', destination => 'session' }) }
    elsif ($c =~ /^plan (.*)/s) { request('ExitPlanMode', { plan => $1 }) }
    elsif ($c =~ /^deaf/) { $deaf = 1; tool('Bash', { command => 'sleep 100', description => 'Wait a long time' }) }
    elsif ($c =~ /^linger/) { $lingers = 1; tool('Bash', { command => 'make test', description => 'Run the tests' }) }
    elsif ($c =~ /^slow/) { text('Working on it'); tool('Bash', { command => 'make test', description => 'Run the tests' }) }
    elsif ($c =~ /^crash/) { text('About to go'); print STDERR "something broke badly\n"; exit 1 }
    elsif ($c =~ /^error (.*)/s) { result($1, is_error => JSON::PP::true, terminal_reason => 'api_error') }
    elsif ($c =~ /^limit (\d+)/) { out({ type => 'rate_limit_event', rate_limit_info => { status => 'rejected', resetsAt => $1 + 0, rateLimitType => 'five_hour', isUsingOverage => JSON::PP::false } }); result('Limit reached', is_error => JSON::PP::true, terminal_reason => 'api_error') }
    elsif ($c =~ /^subagent/) { sys('background_tasks_changed', tasks => [{ task_id => 'b1', task_type => 'local_agent', description => 'Look around' }]); result(text('Started one')); sleep 0.3;
        sys('background_tasks_changed', tasks => []); begin({ message => { content => 'say All done' } }) }
    # Ends its turn with a question, then takes a turn by itself, as after a background command.
    elsif ($c =~ /^aside (\w+) (.*)/s) { my $then = $1; result(text($2)); sleep 0.3; $busy = 1; sys('session_state_changed', state => 'running'); sys('init', session_id => $session, permissionMode => $mode, model => 'claude-fake');
        $then eq 'dies' ? exit 1 : act({ quietly => 'say The command is done', asks => 'say Never mind. Shall I go on?', permits => 'permit ls', works => 'slow', fails => 'error Overloaded' }->{$then}) }
    elsif ($c =~ /^schedule (\{.*\})/s) { my $input = $json->decode($1); my $name = delete $input->{tool}; my $says = delete $input->{says}; tool_done(tool($name, $input), $says); result(text('Scheduled')) }
    # Arranges to come back and does. With "task" it is a command that is done instead.
    elsif ($c =~ /^wakeup ?(task)?/) { my $task = $1; tool_done(tool('ScheduleWakeup', { delaySeconds => 60, reason => 'x' }), 'Next wakeup scheduled');
        sys('background_tasks_changed', tasks => [{ task_id => 'b3', task_type => 'local_bash', description => 'Build' }]) if $task; result(text('Back later')); sleep 0.3;
        sys('background_tasks_changed', tasks => []) if $task; begin({ message => { content => 'say All of it is done' } }) }
    # Has a command running in the background, which is done a while after it was stopped.
    elsif ($c =~ /^behind/) { $behind = 1; sys('background_tasks_changed', tasks => [{ task_id => 'b4', task_type => 'local_bash', description => 'Build' }]); tool('Bash', { command => 'make test', description => 'Run the tests' }) }
    elsif ($c =~ /^offline (\d+)/) { sys('api_retry', attempt => $_, max_retries => 10, retry_delay_ms => 500) for 1 .. $1 }
    elsif ($c =~ /^detach/) { my $pid = fork; if (!$pid) { setpgrp(0, 0); $SIG{TERM} = 'IGNORE'; close STDIN; close STDOUT; close STDERR; sleep 60; exit } print $log $json->encode({ child => $pid }), "\n"; tool('Bash', { command => 'make test', description => 'Run the tests' }) }
    elsif ($c =~ /^delegate/) { sys('background_tasks_changed', tasks => [{ task_id => 'b2', task_type => 'local_agent', description => 'Take for ever' }]); result(text('Started one')) }
    elsif ($c =~ /^quiet/) { $busy = 0; sys('session_state_changed', state => 'idle') }
    elsif ($c =~ /^replay (\w+)/) { open(my $in, '<', "$ENV{FAKE_CAPTURES}/$1.jsonl") or die; @replay = <$in>; replay() }
    elsif ($c =~ /^noise/) { print "not json\n"; out({ type => 'brand_new', x => 1 }); out({ type => 'system', subtype => 'never_seen' }); print '{"type":"assistant","message":{"id":"m1","content":[{"type":"text","text":"cut \ud83d here"},{"type":"odd"}]}}', "\n"; result('Done') }
    elsif ($c =~ /^big (\d+)/) { result(text('x' x $1)) }
    else { result(text("You said: $c")) } }

if ($arg{'--resume'} && $arg{'--resume'} =~ /^0{8}/) {
    <STDIN>; print STDERR "No conversation found\n";
    out({ type => 'result', subtype => 'error_during_execution', is_error => JSON::PP::true, errors => ["No conversation found with session ID: $arg{'--resume'}"], startup_failure_reason => 'resume_target_not_found' });
    sleep 1; exit 1 }

while (my $line = <STDIN>) {
    print $log $line;
    my $m = eval { $json->decode($line) } or exit 1;
    if ($m->{type} eq 'user') {
        lifecycle($m, 'queued');
        if ($busy) { push @queue, $m } else { begin($m) }
    } elsif ($m->{type} eq 'control_request') {
        next if $deaf;
        my ($id, $r) = ($m->{request_id}, $m->{request}); my %body;
        if ($r->{subtype} eq 'interrupt') {
            sleep 0.5 if $lingers;
            my @gone = $r->{cancel_queued} ? splice(@queue) : ();
            lifecycle($_, 'cancelled') for @gone;
            out({ type => 'control_cancel_request', request_id => $_ }) for keys %pending; %pending = ();
            out({ type => 'control_response', response => { subtype => 'success', request_id => $id, response => { still_queued => [] } } });
            result(undef, subtype => 'error_during_execution', is_error => JSON::PP::true, terminal_reason => 'aborted_tools', errors => ['[ede_diagnostic] x']) if $busy;
            if ($behind) { $behind = 0; sleep 0.3; sys('background_tasks_changed', tasks => []); begin({ message => { content => 'say The build is done' } }) }
            next }
        if ($r->{subtype} eq 'cancel_async_message') {
            my ($gone) = grep { $_->{uuid} eq $r->{message_uuid} } @queue; @queue = grep { $_->{uuid} ne $r->{message_uuid} } @queue;
            lifecycle($gone, 'cancelled') if $gone; %body = (cancelled => $gone ? JSON::PP::true : JSON::PP::false) }
        if ($r->{subtype} eq 'set_model' && ($r->{model} // '') eq 'nope') {
            out({ type => 'control_response', response => { subtype => 'error', request_id => $id, error => "Model 'nope' not found" } }); next }
        $mode = $r->{mode} if $r->{subtype} eq 'set_permission_mode';
        out({ type => 'control_response', response => { subtype => 'success', request_id => $id, response => \%body } });
    } elsif ($m->{type} eq 'control_response') {
        my $r = $m->{response}; my $p = delete $pending{$r->{request_id}} or next; my $d = $r->{response};
        sys('session_state_changed', state => 'running');
        if ($p->{replay}) { replay() }
        elsif ($d->{behavior} eq 'deny') { tool_done($p->{id}, $d->{message}, 1); result(text("Denied: $d->{message}")) }
        elsif ($p->{tool} eq 'AskUserQuestion') { my $a = $d->{updatedInput}{answers}; my $say = %$a ? join(', ', map { $a->{$_} } sort keys %$a) : $d->{updatedInput}{response};
            tool_done($p->{id}, "Answered: $say"); $say =~ /^then (.*)/s ? act($1) : result(text("You chose $say")) }
        else { tool_done($p->{id}, 'ok'); result(text('It worked')) }
    }
}
