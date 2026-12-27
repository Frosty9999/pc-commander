//
//  WakeHelpView.swift
//  PC Commander
//

import SwiftUI

/// Instructions for enabling Wake-on-LAN in Windows.
struct WakeHelpView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        step(
                            number: 1,
                            title: "Find the PC's MAC address",
                            detail: "On the PC, open PowerShell and run `getmac /v` (or `ipconfig /all`). Copy the Physical Address of the adapter you use — it looks like AA-BB-CC-DD-EE-FF."
                        )
                        step(
                            number: 2,
                            title: "Add it to the agent config",
                            detail: "Open config.json in %USERPROFILE%\\PCCommander and set \"mac_address\" to that address. Restart the agent, then connect the app once while the PC is on so it picks up the MAC."
                        )
                        step(
                            number: 3,
                            title: "Allow the adapter to wake the PC",
                            detail: "Press Win+X → Device Manager → Network adapters → right-click your Ethernet or Wi-Fi adapter → Properties. On the Power Management tab tick \"Allow this device to wake the computer\" and \"Only allow a magic packet to wake the computer\". On the Advanced tab set \"Wake on Magic Packet\" to Enabled (the wording varies by driver)."
                        )
                        step(
                            number: 4,
                            title: "Check the BIOS",
                            detail: "If the PC still won't wake from fully off, enable \"Wake on LAN\" or \"Power On By PCI-E\" in the PC's BIOS/UEFI settings."
                        )
                        step(
                            number: 5,
                            title: "Turn off Fast Startup (for waking from off)",
                            detail: "Fast Startup can stop Wake-on-LAN from working after a full shutdown. Control Panel → Power Options → Choose what the power buttons do → Change settings that are currently unavailable → untick \"Turn on fast startup\". Waking from Sleep usually works without this."
                        )

                        Text("The wake packet is sent over local broadcast, so the phone has to be on the same Wi-Fi network as the PC. It cannot travel through Tailscale from outside the home.")
                            .font(.footnote)
                            .foregroundStyle(Theme.dimText)
                            .padding(.top, 4)
                    }
                    .padding(20)
                }
            }
            .navigationTitle("Wake-on-LAN")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(Theme.cyan)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func step(number: Int, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .frame(width: 24, height: 24)
                .background(Circle().fill(Theme.cyan.opacity(0.18)))
                .foregroundStyle(Theme.cyan)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(Theme.dimText)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Theme.card)
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Theme.cardStroke, lineWidth: 1)
                )
        )
    }
}
