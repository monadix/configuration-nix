# Establish the work VPN through the least-latent Russian exit, and re-establish
# it when the running tunnel degrades and a better exit is available.
#
# An active tunnel is only re-evaluated when this script chose its exit; a
# manual selection in the controller is left alone.

const good_rtt_ms = 150
const switch_margin_ms = 60
const bad_streak_limit = 2
const switch_cooldown = 15min
const state_dir = '/run/mdr-l2tp'
const ping_count = 4

def controller_get [socket: path, path: string] {
    http get --max-time 5sec --unix-socket $socket $"http://localhost($path)"
}

def vpn_uplink [socket: path] {
    controller_get $socket '/proxies/VPN-UPLINK'
}

def select_node [socket: path, name: string] {
    http put --max-time 5sec --unix-socket $socket --content-type application/json 'http://localhost/proxies/VPN-UPLINK' {name: $name} | ignore
}

def drop_sessions [socket: path] {
    let sessions = (controller_get $socket '/connections' | get connections)
    for session in ($sessions | where {|s| 'VPN-UPLINK' in $s.chains }) {
        try { http delete --max-time 5sec --unix-socket $socket $"http://localhost/connections/($session.id)" } catch { null }
    }
}

# Rank the Russian exits by measured delay: available nodes first, non-LTE
# before LTE, then slowest last. Nodes whose probe fails stay as fallbacks,
# because a failed TCP probe does not prove that UDP transport is unavailable.
def rank_candidates [socket: path] {
    let proxies = (controller_get $socket '/proxies' | get proxies)
    let names = ($proxies.VPN-UPLINK.all | where {|name|
        $name not-in ['DIRECT', 'REJECT'] and ($proxies | get $name | get udp)
    })
    let probed = ($names | par-each --threads 8 {|name|
        let delay = (try {
            let path = $'/proxies/($name | url encode)/delay?url=https://www.gstatic.com/generate_204&timeout=3000'
            (controller_get $socket $path).delay
        } catch { null })
        ({name: $name, delay: $delay, lte: ($name =~ '(?i)LTE')})
    })
    let alive = ($probed | where {|c| $c.delay != null})
    let failed = ($probed | where {|c| $c.delay == null})
    (($alive | where {|c| not $c.lte} | sort-by delay)
        ++ ($alive | where {|c| $c.lte} | sort-by delay)
        ++ ($failed | where {|c| not $c.lte})
        ++ ($failed | where {|c| $c.lte}))
}

def tunnel_peer [] {
    let out = (^ip -j -4 addr show dev mdr-vpn | complete)
    if $out.exit_code != 0 { return null }
    let addr = (try { $out.stdout | from json | get 0.addr_info | get 0 } catch { null })
    if $addr == null { return null }
    $addr.address
}

# The tunnel peer is the work gateway; its round-trip time includes the exit's
# route to it, which is what the exit's own probe cannot see.
def tunnel_stats [] {
    let peer = (tunnel_peer)
    if $peer == null { return null }
    let out = (^ping -c $ping_count -W 2 -i 0.2 $peer | complete)
    let samples = ($out.stdout | parse -r 'time=(?P<ms>[0-9.]+)\s*ms' | get ms | into float)
    if ($samples | is-empty) { return {avg: null, loss: null, samples: 0} }
    {avg: ($samples | math avg), loss: (($ping_count - ($samples | length)) / $ping_count), samples: ($samples | length)}
}

# The tunnel address appears only after PPP has negotiated, which can trail
# nmcli reporting the connection as active.
def wait_tunnel_stats [] {
    let deadline = (date now) + 10sec
    loop {
        let stats = (tunnel_stats)
        if $stats != null { return $stats }
        if (date now) > $deadline { return null }
        sleep 500ms
    }
}

# No samples means ICMP is unavailable, not that the path is congested.
def bad_tunnel [stats] {
    ($stats.samples > 0) and (($stats.avg > $good_rtt_ms) or ($stats.loss >= 0.5))
}

def disconnect [] {
    do { ^nmcli --wait 10 connection down id mdr-l2tp } | complete | ignore
    # NetworkManager can finish deactivation before IPsec and PPP exit.
    let deadline = (date now) + 10sec
    while (['/run/charon.pid', '/run/starter.charon.pid', '/sys/class/net/mdr-vpn'] | any {|p| $p | path exists }) {
        if (date now) > $deadline { error make {msg: 'Previous VPN did not stop'} }
        sleep 200ms
    }
}

# Try the candidates in order and verify each established tunnel. Returns the
# exit that produced a usable tunnel, if any.
def establish [socket: path, candidates: list, --no-gate] {
    disconnect
    mut connected = {ok: false, name: ''}
    for candidate in $candidates {
        try { select_node $socket $candidate.name } catch {
            print --stderr $'Could not select ($candidate.name).'
            continue
        }
        # Discard only this transport's UDP associations between attempts.
        try { drop_sessions $socket } catch { null }
        print $'Trying work VPN using ($candidate.name).'
        let attempt = (do { ^nmcli --wait 35 connection up id mdr-l2tp } | complete)
        if $attempt.exit_code != 0 {
            print --stderr $'VPN attempt using ($candidate.name) failed with nmcli exit code ($attempt.exit_code).'
            disconnect
            continue
        }
        if not $no_gate {
            let stats = (wait_tunnel_stats)
            if $stats == null or (bad_tunnel $stats) {
                print --stderr $'Work VPN through ($candidate.name) has no usable tunnel latency; trying the next exit.'
                disconnect
                continue
            }
            print $'Work VPN connected using ($candidate.name) with ($stats.avg | math round) ms average round-trip.'
        } else {
            print $'Work VPN connected using ($candidate.name).'
        }
        $connected = {ok: true, name: $candidate.name}
        break
    }
    $connected
}

def last_switch_age [] {
    let marker = ($state_dir | path join 'last-switch')
    if not ($marker | path exists) { return null }
    ((date now) - (ls --long $marker | get 0.modified))
}

def bump_streak [] {
    let path = ($state_dir | path join 'bad_streak')
    let next = ((try { open $path | str trim | into int } catch { 0 }) + 1)
    $next | save --force $path
    $next
}

def clear_streak [] {
    rm --force ($state_dir | path join 'bad_streak')
}

def remember_exit [name: string] {
    $name | save --force ($state_dir | path join 'selected')
    clear_streak
}

# Reconnect through a better exit. Without a usable replacement the previous
# exit is restored without the latency gate so the tunnel stays available.
def switch_exit [socket: path, target: list, current: record] {
    let outcome = (establish $socket $target)
    ^touch ($state_dir | path join 'last-switch')
    if $outcome.ok {
        remember_exit $outcome.name
        print $'Switched the work VPN exit to ($outcome.name).'
        return
    }
    let restore = (establish $socket [$current] --no-gate)
    if $restore.ok {
        remember_exit $restore.name
        print --stderr 'No better exit established the work VPN; restored the previous one.'
    } else {
        select_node $socket 'REJECT'
        error make {msg: 'No Russian proxy path established the work VPN'}
    }
}

def check_tunnel [socket: path] {
    let stats = (tunnel_stats)
    if $stats == null { return }
    let current = ((vpn_uplink $socket).now)
    let recorded = (try { open ($state_dir | path join 'selected') | str trim } catch { '' })
    # A manual controller selection is not this script's to replace. Without a
    # record (first run after boot) the running exit is adopted as managed.
    if $recorded != '' and $recorded != $current { return }
    if not (bad_tunnel $stats) {
        clear_streak
        return
    }
    let streak = (bump_streak)
    print $'Work VPN latency through ($current) is ($stats.avg | math round) ms with (($stats.loss * 100) | math round) percent loss.'
    if $streak < $bad_streak_limit { return }
    let age = (last_switch_age)
    if $age != null and $age < $switch_cooldown {
        print 'Skipping exit switch during the cooldown after a recent switch.'
        return
    }
    let ranked = (rank_candidates $socket)
    let found = ($ranked | where {|c| $c.name == $current})
    let current_delay = (if ($found | is-empty) { null } else { $found | first | get delay })
    let better = ($ranked | where {|c| ($c.name != $current) and ($c.delay != null) and (($current_delay == null) or (($c.delay + $switch_margin_ms) <= $current_delay)) })
    if ($better | is-empty) {
        print 'No better Russian exit is available; keeping the current one.'
        return
    }
    let current_record = (if ($found | is-empty) { {name: $current, delay: null, lte: false} } else { $found | first })
    switch_exit $socket $better $current_record
}

def main [socket: path] {
    ^mkdir -p $state_dir
    if (^nmcli -g GENERAL.STATE connection show id mdr-l2tp | str trim) == 'activated' {
        check_tunnel $socket
        return
    }
    # A running Mihomo process can still be initializing its control socket.
    let deadline = (date now) + 30sec
    while not ($socket | path exists) {
        if (date now) > $deadline { error make {msg: 'Mihomo control socket did not become ready'} }
        sleep 200ms
    }
    let ranked = (rank_candidates $socket)
    if ($ranked | is-empty) {
        select_node $socket 'REJECT'
        error make {msg: 'No Russian proxy candidates are available'}
    }
    let outcome = (establish $socket $ranked)
    if $outcome.ok {
        remember_exit $outcome.name
        return
    }
    disconnect
    select_node $socket 'REJECT'
    error make {msg: 'No Russian proxy path established the work VPN'}
}
