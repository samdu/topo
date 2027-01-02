import TopoTools

/// The tools behind the hub's `topo` (`docs/hub.md`, *The mind's reach*), in the order `topo help`
/// lists them. The app makes each one and this puts them in the table, here because the app has no
/// tests of its own: a call that leaves one out does not compile, and one left out of the list
/// fails `HubToolTableTests`. Neither checks that the tool under a label is the one it names.
public enum HubToolTable {
    public static func tools(thing: any Tool, calendar: any Tool, reminders: any Tool, device: any Tool, activity: any Tool,
                             notify: any Tool, devices: any Tool, inbox: any Tool, widget: any Tool, notes: any Tool, secret: any Tool) -> [any Tool] {
        [thing, calendar, reminders, device, activity, notify, devices, inbox, widget, notes, secret]
    }
}
