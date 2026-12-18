//! Talking to the iPhone over USB through usbmuxd (Apple Mobile Device Service on Windows, built in on macOS, usbmuxd on Linux).

use anyhow::{Context, Result, anyhow, bail};
use idevice::{
    IdeviceService,
    afc::opcode::AfcFopenMode,
    house_arrest::HouseArrestClient,
    lockdown::LockdownClient,
    provider::IdeviceProvider,
    usbmuxd::{UsbmuxdAddr, UsbmuxdConnection, UsbmuxdDevice},
};

/// File name the iPhone app looks for in its Documents folder.
pub const PAIRING_FILE_NAME: &str = "pairing.plist";

/// The second pairing record, for iOS 27 and later.
pub const RP_PAIRING_FILE_NAME: &str = "rp_pairing.plist";

pub struct Phone {
    pub addr: UsbmuxdAddr,
    pub device: UsbmuxdDevice,
}

impl Phone {
    pub fn provider(&self) -> impl IdeviceProvider + use<> {
        self.device.to_provider(self.addr.clone(), "ghosted-setup")
    }
}

#[cfg(windows)]
const HINT: &str = "Install iTunes or the \"Apple Devices\" app from the Microsoft Store, open it once, then run this again.";
#[cfg(target_os = "macos")]
const HINT: &str = "macOS provides it; unplug and replug the iPhone, then run this again.";
#[cfg(not(any(windows, target_os = "macos")))]
const HINT: &str = "Install usbmuxd (sudo apt install usbmuxd), make sure it is running, then run this again.";

async fn mux(addr: &UsbmuxdAddr) -> Result<UsbmuxdConnection> {
    addr.connect(1).await.map_err(|e| {
        anyhow!(
            "Can't reach the USB service that talks to iPhones ({e}).\n{}",
            HINT
        )
    })
}

/// Waits for the first USB-connected iPhone.
pub async fn find_phone() -> Result<Phone> {
    let addr = UsbmuxdAddr::default();
    let mut conn = mux(&addr).await?;
    let devices = conn.get_devices().await.map_err(|e| anyhow!("{e}"))?;
    let device = devices
        .into_iter()
        .next()
        .context("No iPhone found. Plug it in with a cable, unlock it, and tap Trust This Computer.")?;
    Ok(Phone { addr, device })
}

/// The lockdown pairing record for this phone: the one iTunes already made, or a fresh one.
pub async fn pairing_record(io: &dyn crate::io::Io, phone: &Phone) -> Result<Vec<u8>> {
    let mut conn = mux(&phone.addr).await?;
    if let Ok(existing) = conn.get_pair_record(&phone.device.udid).await {
        return existing.serialize().map_err(|e| anyhow!("{e}"));
    }

    io.say("No pairing record on this computer yet. Unlock the iPhone and tap Trust.");
    let provider = phone.provider();
    let mut lockdown = LockdownClient::connect(&provider)
        .await
        .map_err(|e| anyhow!("can't open lockdown on the phone: {e}"))?;
    let buid = conn.get_buid().await.map_err(|e| anyhow!("{e}"))?;
    let record = lockdown
        .pair(uuid::Uuid::new_v4().to_string().to_uppercase(), buid, Some("Ghosted Setup"))
        .await
        .map_err(|e| anyhow!("pairing failed (did you tap Trust?): {e}"))?;
    let bytes = record.serialize().map_err(|e| anyhow!("{e}"))?;
    // Keep it so iTunes/other tools see the same pairing.
    if let Err(e) = conn.save_pair_record(&phone.device.udid, bytes.clone()).await {
        io.say(&format!("(could not cache the pairing record in usbmuxd: {e})"));
    }
    Ok(bytes)
}

/// Turns on "Sync with this iPhone over Wi-Fi" (lockdown's `EnableWifiConnections`). Without it the
/// phone's lockdown service closes network connections right after accepting them, which is what
/// Ghosted's loopback connection looks like to it. Needs a secure session over USB.
pub async fn enable_wifi_connections(phone: &Phone, record: &[u8]) -> Result<()> {
    let pairing = idevice::pairing_file::PairingFile::from_bytes(record)
        .map_err(|e| anyhow!("can't read the pairing record: {e}"))?;
    let provider = phone.provider();
    let mut lockdown = LockdownClient::connect(&provider)
        .await
        .map_err(|e| anyhow!("can't open lockdown on the phone: {e}"))?;
    lockdown
        .start_session(&pairing)
        .await
        .map_err(|e| anyhow!("can't start a secure session: {e}"))?;
    lockdown
        .set_value(
            "EnableWifiConnections",
            plist::Value::Boolean(true),
            Some("com.apple.mobile.wireless_lockdown"),
        )
        .await
        .map_err(|e| anyhow!("{e}"))?;
    Ok(())
}

/// Makes the second kind of pairing record ("RPPairing"), which iOS 27 needs because its lockdown
/// service refuses on-device network connections. It is made over USB through the CoreDeviceProxy
/// tunnel; iPhones accept PIN 000000 there. Experimental: not yet tried against a real phone.
pub async fn make_rp_pairing(phone: &Phone, host: &str) -> Result<Vec<u8>> {
    use idevice::{
        RemoteXpcClient,
        core_device_proxy::CoreDeviceProxy,
        remote_pairing::{RemotePairingClient, RpPairingFile},
        rsd::RsdHandshake,
    };

    let provider = phone.provider();
    let proxy = CoreDeviceProxy::connect(&provider)
        .await
        .map_err(|e| anyhow!("can't open the developer tunnel over USB: {e}"))?;
    let rsd_port = proxy.tunnel_info().server_rsd_port;
    let adapter = proxy
        .create_software_tunnel()
        .map_err(|e| anyhow!("{e}"))?;
    let mut adapter = adapter.to_async_handle();

    let rsd_stream = adapter.connect(rsd_port).await.map_err(|e| anyhow!("{e}"))?;
    let handshake = RsdHandshake::new(rsd_stream).await.map_err(|e| anyhow!("{e}"))?;
    let service = handshake
        .services
        .get("com.apple.internal.dt.coredevice.untrusted.tunnelservice")
        .ok_or_else(|| anyhow!("the phone doesn't offer the pairing tunnel service"))?;
    let stream = adapter.connect(service.port).await.map_err(|e| anyhow!("{e}"))?;
    let mut conn = RemoteXpcClient::new(stream).await.map_err(|e| anyhow!("{e}"))?;
    conn.do_handshake().await.map_err(|e| anyhow!("{e}"))?;
    let _ = conn.recv_root().await.map_err(|e| anyhow!("{e}"))?;

    let mut file = RpPairingFile::generate(host);
    let mut client = RemotePairingClient::new(conn, host);
    client
        .connect(&mut file, async || "000000".to_string())
        .await
        .map_err(|e| anyhow!("pairing failed: {e}"))?;
    Ok(file.to_bytes())
}

/// Writes the pairing record to `Documents/pairing.plist` inside the installed app (house arrest).
pub async fn push_pairing(phone: &Phone, bundle_id: &str, record: &[u8]) -> Result<()> {
    push_document(phone, bundle_id, PAIRING_FILE_NAME, record).await
}

/// Where a file named `name` can end up in the app's Documents folder. The phone's AFC root differs
/// between "VendDocuments" (some iOS versions root at Documents, others at the app container, where
/// anything outside /Documents is "Permission denied") so each spelling is tried in turn.
fn locations(name: &str) -> [(bool, String); 3] {
    [
        (false, format!("/Documents/{name}")),
        (false, format!("/{name}")),
        (true, format!("/Documents/{name}")),
    ]
}

async fn open_afc(phone: &Phone, bundle_id: &str, container: bool) -> Result<idevice::afc::AfcClient> {
    let provider = phone.provider();
    let house = HouseArrestClient::connect(&provider)
        .await
        .map_err(|e| anyhow!("house_arrest unavailable: {e}"))?;
    let afc = if container { house.vend_container(bundle_id).await } else { house.vend_documents(bundle_id).await };
    afc.map_err(|e| {
        anyhow!(
            "Couldn't open the Ghosted app's Documents folder ({e}).\n\
             On the iPhone: Settings > General > VPN & Device Management > trust your Apple ID, \
             then run this again."
        )
    })
}

/// Writes a file into the installed app's Documents folder (house arrest).
pub async fn push_document(phone: &Phone, bundle_id: &str, name: &str, data: &[u8]) -> Result<()> {
    let mut errors: Vec<String> = Vec::new();
    for (container, path) in locations(name) {
        let attempt: Result<()> = async {
            let mut afc = open_afc(phone, bundle_id, container).await?;
            let mut file = afc
                .open(path.clone(), AfcFopenMode::WrOnly)
                .await
                .map_err(|e| anyhow!("can't create {name}: {e}"))?;
            file.write_entire(data).await.map_err(|e| anyhow!("{e}"))?;
            file.close().await.map_err(|e| anyhow!("{e}"))?;
            Ok(())
        }
        .await;
        match attempt {
            Ok(()) => return Ok(()),
            Err(e) => errors.push(format!("{path} ({}): {e:#}", if container { "app container" } else { "Documents" })),
        }
    }
    Err(anyhow!("{}", errors.join("\n")))
}

/// Looks for the file where `push_document` could have put it, so the wizard can confirm the push.
pub async fn pairing_pushed(phone: &Phone, bundle_id: &str) -> Result<bool> {
    let mut seen_any = false;
    for (container, path) in locations(PAIRING_FILE_NAME) {
        let Ok(mut afc) = open_afc(phone, bundle_id, container).await else { continue };
        let (dir, _) = path.rsplit_once('/').unwrap_or(("", ""));
        let dir = if dir.is_empty() { "/" } else { dir };
        if let Ok(names) = afc.list_dir(dir).await {
            seen_any |= !names.is_empty();
            if names.iter().any(|n| n == PAIRING_FILE_NAME) {
                return Ok(true);
            }
        }
    }
    if seen_any { Ok(false) } else { bail!("Documents folder looked empty") }
}
