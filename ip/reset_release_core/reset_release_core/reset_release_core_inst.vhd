	component reset_release_core is
		port (
			ninit_done : out std_logic   -- ninit_done
		);
	end component reset_release_core;

	u0 : component reset_release_core
		port map (
			ninit_done => CONNECTED_TO_ninit_done  -- ninit_done.ninit_done
		);

