<?php
/**
 * Deployed-theme marker.
 *
 * ~/bin/gz-theme-receive writes deployed.txt into the theme folder when a
 * deploy says which branch (dev) or tag (prod) and commit it installed:
 *
 *   name=feature/example
 *   sha=0123456789abcdef0123456789abcdef01234567
 *
 * Only when the marker names master or a feature/* branch is it shown: as an
 * HTML comment in wp_head, and as an admin-bar item for administrators.
 * A tag marker (production releases), any other name, or no file shows
 * nothing, so production output is unchanged.
 *
 * Loaded from functions.php:
 *   require_once get_template_directory() . '/inc/deployed-marker.php';
 */

/**
 * Whether a marker name is a dev deploy: master or a feature/* branch.
 * Release tags such as v2026.12.25 do not match.
 *
 * @param string $name Marker name.
 * @return bool
 */
function greenzeta_2026_deploy_marker_is_branch( $name ) {
  return 'master' === $name || 0 === strpos( $name, 'feature/' );
}

/**
 * Read and validate the marker file.
 *
 * @return array|null array( 'name' => string, 'short' => string ) or null.
 */
function greenzeta_2026_get_deploy_marker() {
  static $loaded = false;
  static $marker = null;

  if ( $loaded ) {
    return $marker;
  }
  $loaded = true;

  $file = get_template_directory() . '/deployed.txt';
  if ( ! is_readable( $file ) || filesize( $file ) > 512 ) {
    return null;
  }

  $lines = file( $file, FILE_IGNORE_NEW_LINES );
  if ( ! is_array( $lines ) ) {
    return null;
  }

  $name = '';
  $sha  = '';
  foreach ( $lines as $line ) {
    if ( preg_match( '/^name=([A-Za-z0-9][A-Za-z0-9._\/-]{0,199})$/', $line, $m ) ) {
      $name = $m[1];
    } elseif ( preg_match( '/^sha=([0-9a-f]{40})$/', $line, $m ) ) {
      $sha = $m[1];
    }
  }

  if ( '' === $name || '' === $sha || false !== strpos( $name, '..' ) ) {
    return null;
  }

  $marker = array(
    'name'  => $name,
    'short' => substr( $sha, 0, 7 ),
  );
  return $marker;
}

/**
 * Print the marker as an HTML comment in the page head.
 */
function greenzeta_2026_deploy_marker_head() {
  $marker = greenzeta_2026_get_deploy_marker();
  if ( null === $marker || ! greenzeta_2026_deploy_marker_is_branch( $marker['name'] ) ) {
    return;
  }
  // The validated character set cannot contain "<" or ">", so the
  // comment cannot be closed early. esc_html() is kept as a second guard.
  echo '<!-- gz-theme: ' . esc_html( $marker['name'] ) . ' @ ' . esc_html( $marker['short'] ) . " -->\n";
}
add_action( 'wp_head', 'greenzeta_2026_deploy_marker_head', 1 );

/**
 * Add the marker to the admin bar for administrators.
 *
 * @param WP_Admin_Bar $wp_admin_bar Admin bar instance.
 */
function greenzeta_2026_deploy_marker_admin_bar( $wp_admin_bar ) {
  if ( ! current_user_can( 'manage_options' ) ) {
    return;
  }
  $marker = greenzeta_2026_get_deploy_marker();
  if ( null === $marker || ! greenzeta_2026_deploy_marker_is_branch( $marker['name'] ) ) {
    return;
  }
  $wp_admin_bar->add_node(
    array(
      'id'    => 'gz-theme-deployed',
      'title' => esc_html( 'Theme: ' . $marker['name'] . ' @ ' . $marker['short'] ),
      'meta'  => array(
        'title' => esc_attr__( 'Branch and commit currently deployed', 'greenzeta-2026' ),
      ),
    )
  );
}
add_action( 'admin_bar_menu', 'greenzeta_2026_deploy_marker_admin_bar', 999 );
