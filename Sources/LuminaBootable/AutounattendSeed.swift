// Generates a sidecar autounattend.xml ISO that lets stock Microsoft
// Windows 11 ARM64 installers complete OOBE on Apple Virtualization.framework,
// which exposes no TPM device.
//
// Apple's VZ has no TPM — confirmed by absence of `VZTPM*` /
// `VZTrustedPlatform*` headers in the macOS 26.4 SDK. Stock retail Win11
// Home/Pro ISOs refuse Setup at the compatibility check. The bypass is
// well-documented: set `LabConfig\BypassTPMCheck=1` (and friends) in the
// registry during the WindowsPE pass, before the compat check fires.
//
// Microsoft Setup auto-loads `autounattend.xml` from the root of every
// attached writable drive — USB mass-storage works (it's what we already
// use for the installer ISO via `preferUSBCDROM=true`). We attach a small
// (~1 MB) ISO with `autounattend.xml` at the root via
// `VZUSBMassStorageDeviceConfiguration`. Setup picks it up before the
// compat check and the install proceeds.
//
// The same XML covers OOBE auto-skip so the install reaches a desktop
// without us having to drive virtual mouse/keyboard through
// "Microsoft Account is required" prompts.

import Foundation

public struct AutounattendSeed: Sendable {
    public let bundleRootURL: URL
    public let username: String
    public let password: String
    public let hostname: String
    public let xml: String

    public init(
        bundleRootURL: URL,
        username: String = "lumina",
        password: String = "lumina",
        hostname: String = "lumina-vm",
        language: String = "en-US",
        xml: String? = nil
    ) {
        self.bundleRootURL = bundleRootURL
        self.username = username
        self.password = password
        self.hostname = hostname
        self.xml = xml ?? AutounattendSeed.defaultXML(username: username, password: password, hostname: hostname, language: language)
    }

    /// `BypassNRO` is the magic OOBE step that lets us skip the
    /// "you must connect to internet and sign in to Microsoft" gate.
    /// Without it, recent Win11 ARM ISOs (post-23H2) brick OOBE in a VM
    /// with no working network/MSA.
    public static func language(ofISO iso: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: iso) else { return nil }
        defer { try? handle.close() }
        try? handle.seek(toOffset: 16 * 2048 + 40)
        guard let label = (try? handle.read(upToCount: 32)).map({ String(decoding: $0, as: UTF8.self) }),
              let match = label.firstMatch(of: /_([A-Z]{2})-([A-Z]{2})_/) else { return nil }
        return "\(match.1.lowercased())-\(match.2)"
    }

    public static func defaultXML(username: String, password: String = "lumina", hostname: String, language: String = "en-US") -> String {
        // Use the Pro Volume License key — accepts unattended install
        // and skips product-key prompts. Same key Microsoft documents in
        // their Volume Activation guide; functionally a "deferred
        // activation" placeholder, not a license.
        let proVLKey = "W269N-WFGWX-YVC9B-4J6C9-T83GX"
        let xName = xmlEscape(username)
        let xPassword = xmlEscape(password)
        let xHost = xmlEscape(hostname)
        return #"""
        <?xml version="1.0" encoding="utf-8"?>
        <unattend xmlns="urn:schemas-microsoft-com:unattend">

          <!-- 1. WindowsPE pass: bypass the five Win11 compat checks. -->
          <settings pass="windowsPE">
            <component name="Microsoft-Windows-Setup" processorArchitecture="arm64"
                       publicKeyToken="31bf3856ad364e35" language="neutral"
                       versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
              <RunSynchronous>
                <RunSynchronousCommand wcm:action="add">
                  <Order>1</Order>
                  <Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassTPMCheck /t REG_DWORD /d 1 /f</Path>
                </RunSynchronousCommand>
                <RunSynchronousCommand wcm:action="add">
                  <Order>2</Order>
                  <Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassSecureBootCheck /t REG_DWORD /d 1 /f</Path>
                </RunSynchronousCommand>
                <RunSynchronousCommand wcm:action="add">
                  <Order>3</Order>
                  <Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassRAMCheck /t REG_DWORD /d 1 /f</Path>
                </RunSynchronousCommand>
                <RunSynchronousCommand wcm:action="add">
                  <Order>4</Order>
                  <Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassCPUCheck /t REG_DWORD /d 1 /f</Path>
                </RunSynchronousCommand>
                <RunSynchronousCommand wcm:action="add">
                  <Order>5</Order>
                  <Path>reg add HKLM\SYSTEM\Setup\LabConfig /v BypassStorageCheck /t REG_DWORD /d 1 /f</Path>
                </RunSynchronousCommand>
              </RunSynchronous>
              <UserData>
                <ProductKey>
                  <Key>\#(proVLKey)</Key>
                  <WillShowUI>OnError</WillShowUI>
                </ProductKey>
                <AcceptEula>true</AcceptEula>
                <FullName>Lumina</FullName>
                <Organization>Lumina VM</Organization>
              </UserData>
              <ImageInstall>
                <OSImage>
                  <InstallTo>
                    <DiskID>0</DiskID>
                    <PartitionID>3</PartitionID>
                  </InstallTo>
                </OSImage>
              </ImageInstall>
              <DiskConfiguration>
                <Disk wcm:action="add">
                  <DiskID>0</DiskID>
                  <WillWipeDisk>true</WillWipeDisk>
                  <CreatePartitions>
                    <CreatePartition wcm:action="add">
                      <Order>1</Order>
                      <Type>EFI</Type>
                      <Size>300</Size>
                    </CreatePartition>
                    <CreatePartition wcm:action="add">
                      <Order>2</Order>
                      <Type>MSR</Type>
                      <Size>16</Size>
                    </CreatePartition>
                    <CreatePartition wcm:action="add">
                      <Order>3</Order>
                      <Type>Primary</Type>
                      <Extend>true</Extend>
                    </CreatePartition>
                  </CreatePartitions>
                  <ModifyPartitions>
                    <ModifyPartition wcm:action="add">
                      <Order>1</Order>
                      <PartitionID>1</PartitionID>
                      <Format>FAT32</Format>
                      <Label>System</Label>
                    </ModifyPartition>
                    <ModifyPartition wcm:action="add">
                      <Order>2</Order>
                      <PartitionID>3</PartitionID>
                      <Format>NTFS</Format>
                      <Label>Windows</Label>
                    </ModifyPartition>
                  </ModifyPartitions>
                </Disk>
              </DiskConfiguration>
            </component>
            <component name="Microsoft-Windows-International-Core-WinPE" processorArchitecture="arm64"
                       publicKeyToken="31bf3856ad364e35" language="neutral"
                       versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
              <SetupUILanguage>
                <UILanguage>\#(language)</UILanguage>
              </SetupUILanguage>
              <InputLocale>0409:00000409</InputLocale>
              <SystemLocale>\#(language)</SystemLocale>
              <UILanguage>\#(language)</UILanguage>
              <UserLocale>\#(language)</UserLocale>
            </component>
          </settings>

          <!-- 2. specialize pass: hostname + telemetry off. -->
          <settings pass="specialize">
            <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="arm64"
                       publicKeyToken="31bf3856ad364e35" language="neutral"
                       versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
              <ComputerName>\#(xHost)</ComputerName>
              <TimeZone>UTC</TimeZone>
            </component>
            <component name="Microsoft-Windows-Deployment" processorArchitecture="arm64"
                       publicKeyToken="31bf3856ad364e35" language="neutral"
                       versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
              <RunSynchronous>
                <RunSynchronousCommand wcm:action="add">
                  <Order>1</Order>
                  <Path>reg add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE /v BypassNRO /t REG_DWORD /d 1 /f</Path>
                </RunSynchronousCommand>
              </RunSynchronous>
            </component>
          </settings>

          <!-- 3. oobeSystem pass: skip every "set up your PC" screen. -->
          <settings pass="oobeSystem">
            <component name="Microsoft-Windows-Shell-Setup" processorArchitecture="arm64"
                       publicKeyToken="31bf3856ad364e35" language="neutral"
                       versionScope="nonSxS" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
              <OOBE>
                <HideEULAPage>true</HideEULAPage>
                <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen>
                <HideOnlineAccountScreens>true</HideOnlineAccountScreens>
                <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
                <ProtectYourPC>3</ProtectYourPC>
                <SkipMachineOOBE>true</SkipMachineOOBE>
                <SkipUserOOBE>true</SkipUserOOBE>
              </OOBE>
              <UserAccounts>
                <LocalAccounts>
                  <LocalAccount wcm:action="add">
                    <Name>\#(xName)</Name>
                    <DisplayName>\#(xName)</DisplayName>
                    <Group>Administrators</Group>
                    <Password>
                      <Value>\#(xPassword)</Value>
                      <PlainText>true</PlainText>
                    </Password>
                  </LocalAccount>
                </LocalAccounts>
              </UserAccounts>
              <AutoLogon>
                <Username>\#(xName)</Username>
                <Enabled>true</Enabled>
                <LogonCount>9999999</LogonCount>
                <Password>
                  <Value>\#(xPassword)</Value>
                  <PlainText>true</PlainText>
                </Password>
              </AutoLogon>
              <FirstLogonCommands>
                <SynchronousCommand wcm:action="add">
                  <Order>1</Order>
                  <CommandLine>cmd.exe /c for %d in (D E F G H I J K L M N O P Q R S T U V W X Y Z) do @if exist %d:\NetKVM\w11\ARM64\netkvm.inf for %i in (NetKVM viorng vioserial Balloon viogpudo) do pnputil /add-driver %d:\%i\w11\ARM64\*.inf /install</CommandLine>
                  <Description>Install the virtio network, entropy, serial, balloon and display drivers</Description>
                </SynchronousCommand>
                <SynchronousCommand wcm:action="add">
                  <Order>2</Order>
                  <CommandLine>cmd.exe /c powercfg /change monitor-timeout-ac 0 &amp; powercfg /change standby-timeout-ac 0</CommandLine>
                  <Description>Keep the VM display on and the VM awake</Description>
                </SynchronousCommand>
                <SynchronousCommand wcm:action="add">
                  <Order>3</Order>
                  <CommandLine>cmd.exe /c timeout /t 15 /nobreak &amp; DisplaySwitch.exe /external</CommandLine>
                  <Description>Show the desktop only on the virtio-gpu screen, not the boot framebuffer</Description>
                </SynchronousCommand>
              </FirstLogonCommands>
              <RegisteredOrganization>Lumina VM</RegisteredOrganization>
              <RegisteredOwner>\#(xName)</RegisteredOwner>
              <TimeZone>UTC</TimeZone>
            </component>
          </settings>

        </unattend>
        """#
    }

    public func generate() throws -> URL {
        let data = Data(xml.utf8)
        return try SeedISO.make(
            files: ["autounattend.xml": data, "unattend.xml": data],
            volumeName: "AUTOUNATTEND",
            at: bundleRootURL.appendingPathComponent("autounattend.iso")
        )
    }

    private static func xmlEscape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }
}
