import Foundation
import Testing

/// Which of a machine's mounts Machine Info lists as disks.
@MainActor
@Suite struct MachineInfoTests {
    private static let header = "Filesystem 1024-blocks Used Available Capacity Mounted on"

    /// `df -Pk` on a Mac that has Xcode, a simulator image and a drive plugged in.
    private static let mac = """
    Filesystem                                                                                   1024-blocks      Used Available Capacity  Mounted on
    /dev/disk3s1s1                                                                                 480000000  12000000 180000000     7%    /
    devfs                                                                                                212       212         0   100%    /dev
    /dev/disk3s6                                                                                   480000000   1000000 180000000     1%    /System/Volumes/VM
    /dev/disk3s2                                                                                   480000000   9000000 180000000     5%    /System/Volumes/Preboot
    /dev/disk1s2                                                                                      512000      6000    490000     2%    /System/Volumes/xarts
    /dev/disk3s5                                                                                   480000000 270000000 180000000    60%    /System/Volumes/Data
    map auto_home                                                                                          0         0         0   100%    /System/Volumes/Data/home
    /dev/disk3s3                                                                                   480000000   1500000 180000000     1%    /Volumes/Recovery
    /dev/disk5s1                                                                                    18000000  17500000    500000    98%    /private/var/run/com.apple.security.cryptexd/mnt/com.apple.iPhoneOS.SimulatorRuntime
    devices -- file:///Users/sam/Library/Containers/com.apple.CoreDevice.CoreDeviceService/Data/  1073741824         0 1073741824     0%    /Users/sam/Library/Developer/CoreDevice/DeviceFS
    /dev/disk7s1                                                                                        6144      1712      4088    30%    /System/Developer
    /dev/disk9s1                                                                                    31000000  30000000   1000000    97%    /Volumes/Time Machine 2
    """

    @Test func aMacShowsItsOwnDiskAndPluggedInDrivesOnly() {
        let disks = MachineInfo.parseDisks(Self.mac)
        #expect(disks.map(\.name) == ["System", "Time Machine 2"])
    }

    /// Xcode's device service mounts a folder that claims to be a 1 TiB disk.
    @Test(arguments: [
        "/Users/sam/Library/Developer/CoreDevice/DeviceFS",
        "/Volumes/Homes/sam/Library/Developer/CoreDevice/DeviceFS",
    ])
    func xcodesFolderOfPairedDevicesIsNotADisk(mountPoint: String) {
        let line = "devices -- file:///Users/sam/Library/Containers/com.apple.CoreDevice.CoreDeviceService/Data/"
            + "  1073741824 0 1073741824 0% " + mountPoint
        #expect(MachineInfo.parseDisks(Self.header + "\n" + line).isEmpty)
    }

    /// The same numbers anywhere else are listed, so the rule above is what hides it.
    @Test func aDiskOfThatSizeMountedElsewhereIsShown() {
        let line = "nas:/export  1073741824 0 1073741824 0% /Volumes/Empty"
        #expect(MachineInfo.parseDisks(Self.header + "\n" + line).map(\.name) == ["Empty"])
    }
}
