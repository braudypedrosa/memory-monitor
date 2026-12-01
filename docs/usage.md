# Using Memory Monitor

Click **RAM** in the menu bar. Start with **Memory Pressure** to see whether macOS is under strain. A high used-memory figure alone can be normal. The overview updates every five seconds. The five-minute chart starts filling at launch. Use **Refresh** in the options menu for a new reading or **Open Activity Monitor…** to investigate further.

## Read the memory figures

macOS can reclaim cached memory when an app needs it. The used total excludes free and cached memory. **Other** is the remainder after Memory Monitor accounts for the sampled categories. Swap shows how much disk space macOS is using for swapped memory.

An app group sums the physical footprints of the app and the helpers Memory Monitor can attribute to it. Inaccessible or separately launched processes can be missing. A footprint estimates memory charged to a process. Shared memory, compression, and helpers that restart all affect how much physical RAM becomes available after a process exits.

## Review processes

Choose **Processes** to open **Top apps**. This view considers the current five largest app groups and sorts qualifying rows by **individual process footprint**, largest first. A process qualifies only after at least 30 seconds of measured CPU below 0.1% of one core with no recorded disk reads or writes during that interval.

Eligible helpers have no measured child processes. A whole app is considered only when Memory Monitor can identify the foreground app, the candidate is in the background, and every measured process in its group meets the activity criteria. Search the combined list by app, process name or PID. An empty list can mean the monitor is still collecting samples or nothing currently qualifies. A quiet helper may still hold an open document, tab or call.

Select an **app name** on the overview to open its complete measured process list, including busy and protected processes. Search by process name or PID. **Low CPU** in this list describes the latest sample interval. A single low reading is insufficient for **Top apps**.

## Quit an app or exit a helper

- **Quit…** requests a normal application quit after confirmation. The app can ask you to save work or decline the request. Finder, background services, and Memory Monitor itself are excluded from normal app quit targets.
- **Exit…** lets you review a helper’s app, PID, and last measured footprint. Confirm **Exit Process** to send that individual process a termination request (`SIGTERM`). Memory Monitor rechecks its identity and owning app first. The helper can ignore the signal, interrupt work when it exits, or be restarted by its app.
- **Protected** rows are inspection only. Memory Monitor protects Codex, Claude, and Antigravity, their recognized session processes and helpers, and app or terminal processes that host those sessions. Restrictions also cover other users’ processes, system services, system extensions, and targets whose identity cannot be verified.

An **exited** result means macOS reported the selected process ended. Use the next memory readings to see the effect.

## Inspect Chrome tabs

1. In Chrome, choose **Window > Task manager**. Keep one Task Manager window open.
2. Select **Tabs and extensions**, clear the search, and make sure **Task**, **Memory footprint**, and **Process ID** are visible. Sort **Memory footprint** highest first and scroll to the top.
3. In Memory Monitor, choose **Chrome Tabs**, then **Refresh Tabs**. If asked, choose **Allow Access…** and enable Memory Monitor under **System Settings > Privacy & Security > Accessibility**. Refresh again.

Accessibility is optional and grants broad access. The regular memory and process views work without it. On **Refresh Tabs**, Memory Monitor checks Chrome window titles to locate Task Manager and reads its visible rows. Up to five tab entries appear. Tab titles, including visible private tab titles marked **Private**, stay locally in memory. Memory Monitor does not write them to a log or transmit them. You can revoke access in the same system setting.

Chrome reports process footprints. **Shared** means multiple visible tasks use the same process. Count that footprint once. Other tasks sharing a process can be offscreen, and a tab can use additional processes. Refresh manually for a new snapshot.

## If a reading is unavailable

- **Chrome tabs:** Check the permission, columns, filter, and scroll position above. If the rows change during sampling or Chrome exposes an ambiguous table, refresh once the list settles.
- **Temperature:** **CPU E-core** reads one efficiency-core sensor, `Te05`, validated only on Mac16,8 (M4 Pro). The undocumented sensor mapping has no independent calibration. **Temp unavailable** is expected on other models or when the sensor cannot be read.
- **Memory:** If sampling fails, the overview can retain its last reading. Use **Refresh** to retry. macOS may also omit the pressure reading.

[Back to the project overview](../README.md)
