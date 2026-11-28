// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

import {Script, console2} from "forge-std/Script.sol";
import {IPayable} from "reactive-lib/interfaces/IPayable.sol";
import {DemoOrigin} from "../src/DemoOrigin.sol";
import {DemoDest} from "../src/DemoDest.sol";
import {CaseBoard} from "../src/CaseBoard.sol";
import {PatientRC} from "../src/PatientRC.sol";
import {WatchdogRC} from "../src/WatchdogRC.sol";

/// Three steps, one script contract each, because the two networks need separate RPCs:
///   1. DeployOrigin   on Ethereum Sepolia  -> DemoOrigin, DemoDest, CaseBoard   (writes deployments/origin.json)
///   2. DeployReactive on Reactive Lasna    -> PatientRC, WatchdogRC             (writes deployments/reactive.json)
///   3. LinkBoard      on Ethereum Sepolia  -> CaseBoard.setWatchdog(WatchdogRC)
/// Every amount and timer is an environment variable with a default, so a rehearsal on a local fork and the
/// real run use the same code. Nothing here reads a private key: sign with `--account <keystore>`.
abstract contract Net is Script {
    uint256 internal constant SEPOLIA = 11155111;
    uint256 internal constant LASNA = 5318007;
    // dev.reactive.network/origins-and-destinations (read 2026-11-28)
    address internal constant SEPOLIA_CALLBACK_PROXY = 0xAa14d9Cd0f788Ca23d11805986C1d8bd035D23b4;
    // dev.reactive.network/subscriptions, "Subscribing To CRON Events" (read 2026-11-28)
    address internal constant CRON_EMITTER = 0x0000000000000000000000000000000000fffFfF;
    uint256 internal constant CRON100_TOPIC0 = 0xb49937fb8970e19fd46d48f7e3fb00d659deac0347f79cd7cb542f0fc1503c70;
    uint256 internal constant PING_TOPIC0 = uint256(keccak256("Ping(uint256,address,uint256)"));

    function _dir() internal view returns (string memory) {
        return vm.envOr("DEPLOYMENTS_DIR", string("./deployments"));
    }

    function _originFile() internal view returns (string memory) {
        return string.concat(_dir(), "/origin.json");
    }

    function _reactiveFile() internal view returns (string memory) {
        return string.concat(_dir(), "/reactive.json");
    }
}

contract DeployOrigin is Net {
    function run() external {
        require(block.chainid == SEPOLIA, "run against Ethereum Sepolia (11155111)");
        address diagnoser = vm.envAddress("DIAGNOSER");
        // Callback contracts pay the proxy for each delivery from their own balance (AbstractPayer.pay).
        uint256 destFund = vm.envOr("DEST_FUND", uint256(0.001 ether));
        uint256 boardFund = vm.envOr("BOARD_FUND", uint256(0.003 ether));

        vm.startBroadcast();
        DemoOrigin origin = new DemoOrigin();
        DemoDest dest = new DemoDest{value: destFund}(IPayable(payable(SEPOLIA_CALLBACK_PROXY)));
        CaseBoard board = new CaseBoard{value: boardFund}(IPayable(payable(SEPOLIA_CALLBACK_PROXY)), diagnoser);
        vm.stopBroadcast();

        string memory k = "origin";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeUint(k, "block", block.number);
        vm.serializeAddress(k, "callbackProxy", SEPOLIA_CALLBACK_PROXY);
        vm.serializeAddress(k, "diagnoser", diagnoser);
        vm.serializeAddress(k, "demoOrigin", address(origin));
        vm.serializeAddress(k, "demoDest", address(dest));
        string memory out = vm.serializeAddress(k, "caseBoard", address(board));
        vm.writeJson(out, _originFile());
        console2.log("DemoOrigin", address(origin));
        console2.log("DemoDest  ", address(dest));
        console2.log("CaseBoard ", address(board));
    }
}

contract DeployReactive is Net {
    function run() external {
        require(block.chainid == LASNA, "run against Reactive Lasna (5318007)");
        string memory o = vm.readFile(_originFile());
        address origin = vm.parseJsonAddress(o, ".demoOrigin");
        address dest = vm.parseJsonAddress(o, ".demoDest");
        address board = vm.parseJsonAddress(o, ".caseBoard");
        address diagnoser = vm.parseJsonAddress(o, ".diagnoser");
        uint256 originChain = vm.parseJsonUint(o, ".chainId");

        // lREACT amounts. The patient is funded for only a few reactions on purpose: it must run dry (scenario A).
        uint256 patientFund = vm.envOr("PATIENT_FUND", uint256(0.02 ether));
        uint256 watchdogFund = vm.envOr("WATCHDOG_FUND", uint256(0.7 ether));
        // Scenario C deploys the patient with a wrong topic hash; the default is the right one.
        uint256 patientTopic = vm.envOr("PATIENT_TOPIC0", PING_TOPIC0);

        WatchdogRC.Config memory c;
        c.originChainId = originChain;
        c.origin = origin;
        c.dest = dest;
        c.board = board;
        c.diagnoser = diagnoser;
        c.cronContract = CRON_EMITTER;
        c.cronTopic0 = vm.envOr("CRON_TOPIC0", CRON100_TOPIC0);
        c.stallTimeout = uint64(vm.envOr("STALL_TIMEOUT", uint256(180)));
        c.rxTimeout = uint64(vm.envOr("RX_TIMEOUT", uint256(3600)));
        c.cooldown = uint64(vm.envOr("COOLDOWN", uint256(600)));
        c.perCaseCap = vm.envOr("PER_CASE_CAP", uint256(0.1 ether));
        c.dailyCap = vm.envOr("DAILY_CAP", uint256(0.3 ether));
        c.minSelfReserve = vm.envOr("MIN_SELF_RESERVE", uint256(0.2 ether));

        vm.startBroadcast();
        PatientRC patient = new PatientRC{value: patientFund}(originChain, origin, dest, patientTopic);
        c.patient = address(patient);
        WatchdogRC dog = new WatchdogRC{value: watchdogFund}(c);
        vm.stopBroadcast();

        string memory k = "reactive";
        vm.serializeUint(k, "chainId", block.chainid);
        vm.serializeUint(k, "block", block.number);
        vm.serializeAddress(k, "patientRC", address(patient));
        string memory out = vm.serializeAddress(k, "watchdogRC", address(dog));
        vm.writeJson(out, _reactiveFile());
        console2.log("PatientRC ", address(patient));
        console2.log("WatchdogRC", address(dog));
    }
}

contract LinkBoard is Net {
    function run() external {
        require(block.chainid == SEPOLIA, "run against Ethereum Sepolia (11155111)");
        address board = vm.parseJsonAddress(vm.readFile(_originFile()), ".caseBoard");
        // The network overwrites the first callback argument with the requesting reactive contract's address,
        // so the board is linked to the WatchdogRC address itself (dev.reactive.network/subscriptions).
        address dog = vm.parseJsonAddress(vm.readFile(_reactiveFile()), ".watchdogRC");
        vm.startBroadcast();
        CaseBoard(payable(board)).setWatchdog(dog);
        vm.stopBroadcast();
        console2.log("CaseBoard.watchdog =", dog);
    }
}
