#!/bin/sh
for b in 32 26; do for f in 48000.0 44100.0 96000.0; do
  iverilog -g2012 -DBPS=$b -DFS=$f -o rb.vvp tb_rx_b.v asrc_rx_i2s.v && vvp -n rb.vvp | grep -E "rx rev|RESULT"
done; done
