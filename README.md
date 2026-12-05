# What this repo is about?
I have this pretty old Samsung M2675FN printer that's still running fine. However my M1 mac won't talk with this printer which is a real pain in my you know what. In AI era I wanted to try reverse engineer it and see if it's possible to create a new driver that will support latest macOS

This project explores my struggle to to keep the Samsung Xpress M2675FN printer operational on Apple Silicon Macbook Pro M1.

## Run on macOS

The experimental bridge lets Image Capture discover the scanner over Bonjour and sends scan requests to the Samsung over SSIP. Open Terminal in the repository directory. The scripts use the Perl, Bonjour, and image conversion tools included with macOS.

### Try the demo without a printer

```sh
/usr/bin/perl escl-test-scanner.pl
```

Open **Image Capture**, select **ESCL Test Scanner** under **Shared**, and click **Overview** or **Scan**. The demo returns a generated test page. Press **Control-C** in Terminal to stop the bridge.

### Scan from the Samsung over Ethernet

1. Connect the M2675FN by Ethernet to the Mac's local network and find the printer's IP address.
2. Place an A4 document on the flatbed and start the bridge. Replace the example address with the printer's address.

   ```sh
   /usr/bin/perl escl-test-scanner.pl --ssip 192.168.1.50
   ```

3. Open **Image Capture** and choose **Samsung SSIP Bridge**. Click **Overview**, select the scan area, and click **Scan**. The prototype requests A4 grayscale at 150 DPI over TCP 9400 and serves the JPEG through eSCL on local TCP port 8765. On an Apple Silicon M1 running macOS 26.6, Image Capture displayed the A4 overview and saved a full-page scan from a physical M2675FN over Ethernet. The bridge returned 1240 × 1754-pixel JPEGs at 150 DPI.

For troubleshooting, add `--save-jpeg "$HOME/Desktop"` after the IP address to save the JPEG returned by the bridge. Run one bridge instance at a time because the modes share port 8765.

### Run the SSIP simulator

```sh
/usr/bin/perl test-ssip-simulator.pl
```

The simulator runs on loopback and checks the SSIP command sequence, fragmented TCP reads, A4 image assembly, cropping, and cleanup after an invalid reply. It needs no physical scanner.


## Disclaimer

This independent project exists solely for education and interoperability. EU and Polish law provide limited exceptions for obtaining information necessary for interoperability of independently created software, subject to statutory conditions. [Directive 2009/24/EC, Article 6](https://eur-lex.europa.eu/legal-content/EN/ALL/?uri=CELEX%3A32009L0024) · [Polish Copyright and Related Rights Act, Article 75(2)(3) and (3)](https://eli.gov.pl/api/acts/DU/2025/24/text/O/D20250024.pdf)

This repository is reserved for independently written source code and original analysis notes. It's free of manufacturer binaries, original drivers and installers, extracted assets, and decompiled code from Samsung owned files outside the repository.

Samsung is a registered trademark of Samsung Electronics Co., Ltd. The project uses the name to identify compatible hardware and has no affiliation with or endorsement from Samsung.

## License and warranty

This project uses the [MIT License](LICENSE). The experimental software is provided **AS IS**, without warranty of any kind, express or implied. The license sets out the applicable limitation of liability.
