on run
  display dialog "Install the Lua edition of Still Exporter for Resolve Free?\n\nThis uses a simpler Fusion dialog and Console progress. It needs a video clip open on the Fusion page. Existing Lua copies will be backed up. The Python edition will remain unchanged." with title "Still Exporter Free Installer" buttons {"Cancel", "Install"} default button "Install" cancel button "Cancel"
  set resourceDirectory to (POSIX path of (path to me)) & "Contents/Resources/"
  set userDirectory to POSIX path of (path to home folder)
  try
    set resultText to do shell script "/bin/sh " & quoted form of (resourceDirectory & "install-free.sh") & " " & quoted form of userDirectory
    display dialog resultText with title "Installation Complete" buttons {"OK"} default button "OK"
  on error errorText number errorNumber
    if errorNumber is not -128 then
      display dialog "Installation failed.\n\n" & errorText with title "Still Exporter Free Installer" buttons {"OK"} default button "OK" with icon stop
    end if
  end try
end run
