import Foundation

private func decodeStatus(_ json: String) throws -> NetworkStatus {
    try JSONDecoder().decode(NetworkStatus.self, from: Data(json.utf8))
}

private func makeStatus(
    devName: String = "utun0",
    peerId: Int = 1,
    hostname: String = "local-node",
    running: Bool = true,
    conns: [(id: String, tx: Int, rx: Int)]
) -> NetworkStatus {
    let pairs = conns.enumerated().map { idx, conn in
        NetworkStatus.PeerRoutePair(
            route: NetworkStatus.Route(
                peerId: idx + 2,
                ipv4Addr: nil,
                ipv6Addr: nil,
                nextHopPeerId: idx + 2,
                cost: 1,
                pathLatency: 10,
                hostname: "remote-\(idx)",
                stunInfo: nil,
                instId: "inst-\(idx)",
                version: "2.7.2"
            ),
            peer: NetworkStatus.PeerInfo(
                peerId: idx + 2,
                conns: [
                    NetworkStatus.PeerConnInfo(
                        connId: conn.id,
                        myPeerId: peerId,
                        isClient: true,
                        peerId: idx + 2,
                        features: [],
                        tunnel: nil,
                        stats: NetworkStatus.PeerConnStats(
                            rxBytes: conn.rx,
                            txBytes: conn.tx,
                            rxPackets: 0,
                            txPackets: 0,
                            latencyUs: 1000
                        ),
                        lossRate: 0
                    )
                ]
            )
        )
    }
    return NetworkStatus(
        devName: devName,
        myNodeInfo: NetworkStatus.MyNodeInfo(
            virtualIPv4: nil,
            virtualIPv6: nil,
            hostname: hostname,
            version: "2.7.2",
            ips: nil,
            stunInfo: nil,
            listeners: nil,
            vpnPortalCfg: nil,
            peerID: peerId
        ),
        events: [],
        routes: pairs.map(\.route),
        peers: pairs.compactMap(\.peer),
        peerRoutePairs: pairs,
        running: running,
        errorMsg: nil
    )
}

@main
private enum StatusModelsTests {
    static func main() throws {
        try testOverlayPeerDecodingAndSeparation()
        try testLegacyV264DecodingCompatibility()
        testTrafficRateBaselineAndDelta()
        testTrafficRateDisconnectAndReconnect()
        testTrafficRateBackwardCounter()
        testTrafficRateRealElapsedTime()
        testTrafficRateInstanceSwitchAndDisconnectReset()
        print("PASS: overlay peer separation/owner lookup, v2.6.4/v2.7.2 decoding, per-connection traffic rate tracking")
    }

    private static func testOverlayPeerDecodingAndSeparation() throws {
        let json = """
        {
          "dev_name": "utun3",
          "running": true,
          "my_node_info": {
            "hostname": "local-node",
            "version": "2.7.2",
            "peer_id": 1,
            "stun_info": {
              "udp_nat_type": "FullCone"
            }
          },
          "peer_route_pairs": [
            {
              "route": {
                "peer_id": 2,
                "hostname": "remote-device",
                "next_hop_peer_id": 41,
                "cost": 3,
                "version": "2.7.2"
              },
              "peer": {
                "peer_id": 2,
                "conns": [
                  {
                    "conn_id": "conn-a",
                    "stats": {
                      "tx_bytes": "2048",
                      "rx_bytes": "4096"
                    }
                  }
                ]
              }
            },
            {
              "route": {
                "peer_id": 41,
                "hostname": "",
                "next_hop_peer_id": 41,
                "cost": 1,
                "feature_flag": {
                  "overlay_owner_peer_id": 1,
                  "disable_relay_data": true,
                  "need_p2p": true
                }
              }
            },
            {
              "route": {
                "peer_id": 42,
                "hostname": "",
                "next_hop_peer_id": 42,
                "cost": 1,
                "feature_flag": {
                  "overlay_owner_peer_id": 2
                }
              }
            }
          ]
        }
        """

        let status = try decodeStatus(json)
        precondition(status.running)
        precondition(status.myNodeInfo?.stunInfo?.udpNATType == .fullCone)
        precondition(status.peerRoutePairs.count == 3)

        // Device rows exclude overlay peers
        let devices = status.devicePeerRoutePairs
        precondition(devices.count == 1)
        precondition(devices[0].route.peerId == 2)
        precondition(status.isOverlayNextHop(for: devices[0]))

        // Overlay peers preserve order and owner Peer ID
        let overlays = status.overlayPeers
        precondition(overlays.count == 2)
        precondition(overlays[0] == NetworkStatus.OverlayPeer(peerId: 41, ownerPeerId: 1))
        precondition(overlays[1] == NetworkStatus.OverlayPeer(peerId: 42, ownerPeerId: 2))
        precondition(status.overlayOwnerByPeerId == [41: 1, 42: 2])

        // Feature flags decoded cleanly
        let overlayFlags = status.peerRoutePairs[1].route.featureFlag
        precondition(overlayFlags?.overlayOwnerPeerId == 1)
        precondition(overlayFlags?.disableRelayData == true)
        precondition(overlayFlags?.needP2P == true)
        precondition(overlayFlags?.isPublicServer == false)
    }

    private static func testLegacyV264DecodingCompatibility() throws {
        let legacyJSON = """
        {
          "dev_name": "utun1",
          "running": true,
          "my_node_info": {
            "hostname": "legacy-node",
            "version": "2.6.4",
            "peer_id": 10,
            "stun_info": {
              "udp_nat_type": 3,
              "tcp_nat_type": 0,
              "last_update_time": 1700000000
            }
          },
          "peer_route_pairs": [
            {
              "route": {
                "peer_id": 11,
                "hostname": "legacy-peer",
                "next_hop_peer_id": 11,
                "cost": 1,
                "path_latency": 20,
                "inst_id": "legacy-inst",
                "version": "2.6.4",
                "feature_flag": {
                  "is_public_server": true,
                  "avoid_relay_data": false,
                  "kcp_input": true,
                  "no_relay_kcp": false,
                  "support_conn_list_sync": true,
                  "quic_input": false,
                  "no_relay_quic": false
                }
              },
              "peer": {
                "peer_id": 11,
                "conns": [
                  {
                    "conn_id": "legacy-conn",
                    "my_peer_id": 10,
                    "is_client": true,
                    "peer_id": 11,
                    "features": [],
                    "stats": {
                      "rx_bytes": 1000,
                      "tx_bytes": 500,
                      "rx_packets": 10,
                      "tx_packets": 5,
                      "latency_us": 20000
                    },
                    "loss_rate": 0.0
                  }
                ]
              }
            }
          ]
        }
        """

        let status = try decodeStatus(legacyJSON)
        precondition(status.overlayPeers.isEmpty)
        precondition(status.devicePeerRoutePairs.count == 1)
        precondition(!status.isOverlayNextHop(for: status.devicePeerRoutePairs[0]))
        precondition(status.devicePeerRoutePairs[0].route.featureFlag?.isPublicServer == true)
        precondition(status.devicePeerRoutePairs[0].route.featureFlag?.overlayOwnerPeerId == nil)
        precondition(status.myNodeInfo?.stunInfo?.udpNATType == .fullCone)
    }

    private static func testTrafficRateBaselineAndDelta() {
        let miB = 1024 * 1024
        let giB = 1024 * miB
        var tracker = TrafficRateTracker()
        let t0 = Date(timeIntervalSince1970: 1_000)

        // First sample sets baseline with zero rate (no lifetime-total spike)
        let r0 = tracker.recordSample(
            status: makeStatus(conns: [(id: "a", tx: 10 * giB, rx: 4 * giB)]),
            at: t0
        )
        precondition(r0 == .zero)

        // Second sample after 2s computes per-second rate
        let r1 = tracker.recordSample(
            status: makeStatus(conns: [(id: "a", tx: 10 * giB + 2 * miB, rx: 4 * giB + 4 * miB)]),
            at: t0.addingTimeInterval(2)
        )
        precondition(abs(r1.txBytesPerSecond - Double(miB)) < 0.01)
        precondition(abs(r1.rxBytesPerSecond - Double(2 * miB)) < 0.01)
    }

    private static func testTrafficRateDisconnectAndReconnect() {
        let miB = 1024 * 1024
        let giB = 1024 * miB
        var tracker = TrafficRateTracker()
        let t0 = Date(timeIntervalSince1970: 2_000)

        _ = tracker.recordSample(
            status: makeStatus(conns: [
                (id: "a", tx: 1 * giB, rx: 1 * giB),
                (id: "b", tx: 8 * giB, rx: 8 * giB),
            ]),
            at: t0
        )

        // Peer b disconnects while a keeps sending
        let r1 = tracker.recordSample(
            status: makeStatus(conns: [
                (id: "a", tx: 1 * giB + 2 * miB, rx: 1 * giB),
            ]),
            at: t0.addingTimeInterval(2)
        )
        precondition(abs(r1.txBytesPerSecond - Double(miB)) < 0.01)
        precondition(abs(r1.rxBytesPerSecond - 0) < 0.01)

        // Peer b reconnects on new conn_id b2 that already carries 3 GiB
        let r2 = tracker.recordSample(
            status: makeStatus(conns: [
                (id: "a", tx: 1 * giB + 4 * miB, rx: 1 * giB),
                (id: "b2", tx: 3 * giB, rx: 3 * giB),
            ]),
            at: t0.addingTimeInterval(4)
        )
        precondition(abs(r2.txBytesPerSecond - Double(miB)) < 0.01)
        precondition(abs(r2.rxBytesPerSecond - 0) < 0.01)
    }

    private static func testTrafficRateBackwardCounter() {
        let miB = 1024 * 1024
        let giB = 1024 * miB
        var tracker = TrafficRateTracker()
        let t0 = Date(timeIntervalSince1970: 3_000)

        _ = tracker.recordSample(
            status: makeStatus(conns: [(id: "a", tx: 5 * giB, rx: 5 * giB)]),
            at: t0
        )

        // Counter drops (e.g. restart): rate is 0, never negative
        let r1 = tracker.recordSample(
            status: makeStatus(conns: [(id: "a", tx: 1 * miB, rx: 2 * miB)]),
            at: t0.addingTimeInterval(2)
        )
        precondition(r1 == .zero)

        // Next sample resumes normal positive delta
        let r2 = tracker.recordSample(
            status: makeStatus(conns: [(id: "a", tx: 3 * miB, rx: 2 * miB)]),
            at: t0.addingTimeInterval(4)
        )
        precondition(abs(r2.txBytesPerSecond - Double(miB)) < 0.01)
        precondition(abs(r2.rxBytesPerSecond - 0) < 0.01)
    }

    private static func testTrafficRateRealElapsedTime() {
        let miB = 1024 * 1024
        var tracker = TrafficRateTracker()
        let t0 = Date(timeIntervalSince1970: 4_000)

        _ = tracker.recordSample(
            status: makeStatus(conns: [(id: "a", tx: 0, rx: 0)]),
            at: t0
        )

        // 60 seconds actually elapse before next sample
        let r1 = tracker.recordSample(
            status: makeStatus(conns: [(id: "a", tx: 60 * miB, rx: 0)]),
            at: t0.addingTimeInterval(60)
        )
        precondition(abs(r1.txBytesPerSecond - Double(miB)) < 0.01)
        precondition(abs(r1.rxBytesPerSecond - 0) < 0.01)

        // Clock steps backwards: safely re-baselines to 0
        let r2 = tracker.recordSample(
            status: makeStatus(conns: [(id: "a", tx: 62 * miB, rx: 0)]),
            at: t0.addingTimeInterval(50)
        )
        precondition(r2 == .zero)
    }

    private static func testTrafficRateInstanceSwitchAndDisconnectReset() {
        let miB = 1024 * 1024
        let giB = 1024 * miB
        var tracker = TrafficRateTracker()
        let t0 = Date(timeIntervalSince1970: 5_000)

        _ = tracker.recordSample(
            status: makeStatus(peerId: 1, conns: [(id: "a", tx: 1 * miB, rx: 1 * miB)]),
            instanceKey: "net-1",
            at: t0
        )

        // Switch instance -> baseline reset, rate is 0 even with huge counters
        let rSwitch = tracker.recordSample(
            status: makeStatus(peerId: 2, conns: [(id: "a", tx: 9 * giB, rx: 9 * giB)]),
            instanceKey: "net-2",
            at: t0.addingTimeInterval(2)
        )
        precondition(rSwitch == .zero)

        let rAfterSwitch = tracker.recordSample(
            status: makeStatus(peerId: 2, conns: [(id: "a", tx: 9 * giB + 2 * miB, rx: 9 * giB)]),
            instanceKey: "net-2",
            at: t0.addingTimeInterval(4)
        )
        precondition(abs(rAfterSwitch.txBytesPerSecond - Double(miB)) < 0.01)
        precondition(abs(rAfterSwitch.rxBytesPerSecond - 0) < 0.01)

        // Disconnect (nil status) resets baseline
        let rDisconnected = tracker.recordSample(status: nil, instanceKey: nil, at: t0.addingTimeInterval(6))
        precondition(rDisconnected == .zero)
        precondition(tracker.previousCounters == nil)

        // Reconnect sets new baseline without spike
        let rReconnected = tracker.recordSample(
            status: makeStatus(peerId: 2, conns: [(id: "a", tx: 12 * giB, rx: 12 * giB)]),
            instanceKey: "net-2",
            at: t0.addingTimeInterval(8)
        )
        precondition(rReconnected == .zero)

        // Stopped status (running == false) also resets baseline
        let rStopped = tracker.recordSample(
            status: makeStatus(peerId: 2, running: false, conns: [(id: "a", tx: 12 * giB, rx: 12 * giB)]),
            instanceKey: "net-2",
            at: t0.addingTimeInterval(10)
        )
        precondition(rStopped == .zero)
        precondition(tracker.previousCounters == nil)
    }
}
