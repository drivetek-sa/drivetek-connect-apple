import SwiftUI

struct AboutView: View {
    var splitLeadingInset: Bool = false

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "Unknown"
    }
    
    private var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "Unknown"
    }
    
    private var copyright: String {
        let year = Calendar.current.component(.year, from: Date())
        return "© \(year) Fossorial, Inc."
    }
    
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("Version")
                        Spacer()
                        Text("\(appVersion) (\(buildNumber))")
                            .foregroundColor(.secondary)
                    }
                    
                    HStack {
                        Text("Copyright")
                        Spacer()
                        Text(copyright)
                            .foregroundColor(.secondary)
                    }

                    // Drivetek Connect is a rebranded build; AGPL-3.0 asks for a source link.
                    Link(destination: URL(string: "https://github.com/t1nk333r/drivetek-connect-apple")!) {
                        HStack {
                            Text("Source (AGPL-3.0)")
                            Spacer()
                            Image(systemName: "arrow.up.forward")
                                .foregroundColor(.secondary)
                                .font(.caption)
                        }
                    }
                } header: {
                    Text("Application")
                } footer: {
                    Text("Drivetek Connect is a rebranded build of the Pangolin client.")
                }
                
                Section {
                    Link(destination: URL(string: "https://docs.pangolin.net/")!) {
                        HStack {
                            Text("Documentation")
                            Spacer()
                            Image(systemName: "arrow.up.forward")
                                .foregroundColor(.secondary)
                                .font(.caption)
                        }
                    }
                    
                    Link(destination: URL(string: "https://docs.pangolin.net/about/how-pangolin-works")!) {
                        HStack {
                            Text("How Pangolin Works")
                            Spacer()
                            Image(systemName: "arrow.up.forward")
                                .foregroundColor(.secondary)
                                .font(.caption)
                        }
                    }
                } header: {
                    Text("Documentation")
                }
                
                Section {
                    Link(destination: URL(string: "https://pangolin.net/tos")!) {
                        HStack {
                            Text("Terms of Service")
                            Spacer()
                            Image(systemName: "arrow.up.forward")
                                .foregroundColor(.secondary)
                                .font(.caption)
                        }
                    }
                    
                    Link(destination: URL(string: "https://pangolin.net/privacy")!) {
                        HStack {
                            Text("Privacy Policy")
                            Spacer()
                            Image(systemName: "arrow.up.forward")
                                .foregroundColor(.secondary)
                                .font(.caption)
                        }
                    }
                } header: {
                    Text("Legal")
                }

                Section {
                    NavigationLink {
                        LogsView()
                    } label: {
                        Text("Logs")
                    }
                } header: {
                    Text("Troubleshooting")
                } footer: {
                    Text("Messages from the app and the tunnel. Share them when reporting a problem.")
                }
            }
            .navigationTitle("About")
            .navigationBarTitleDisplayMode(.inline)
            .splitPaneLeadingInset(splitLeadingInset)
        }
    }
}
